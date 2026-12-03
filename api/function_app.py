"""Photo gallery API (Azure Functions, Python v2 programming model).

HTTP functions (called by the frontend, protected by Entra ID):
    POST /api/photos   upload a photo, reject copies, return an on-chain signature
    GET  /api/photos   list gallery entries with short-lived thumbnail links

Event-triggered function (no HTTP):
    make_thumbnail     runs for every message on the "thumbnail-jobs" queue

Every Azure service is reached with the app's managed identity
(DefaultAzureCredential). There are no keys or passwords in this file.
"""

import hashlib
import io
import json
import logging
import os
import re
from datetime import datetime, timedelta, timezone

import azure.functions as func
import imagehash
import jwt
from azure.cosmos import CosmosClient, exceptions as cosmos_errors
from azure.identity import DefaultAzureCredential
from azure.keyvault.secrets import SecretClient
from azure.storage.blob import BlobSasPermissions, BlobServiceClient, generate_blob_sas
from azure.storage.queue import QueueClient, TextBase64EncodePolicy
from eth_account import Account
from eth_account.messages import encode_defunct
from eth_utils import keccak
from PIL import Image, ImageOps

app = func.FunctionApp(http_auth_level=func.AuthLevel.ANONYMOUS)

# --- Settings (addresses only, set by Terraform) ----------------------------

CLIENT_ID = os.environ["ENTRA_CLIENT_ID"]
CONTRACT_ADDRESS = os.environ["CONTRACT_ADDRESS"]
PHOTOS_CONTAINER = "photos"
THUMBNAILS_CONTAINER = "thumbnails"

MAX_UPLOAD_BYTES = 10 * 1024 * 1024
SIMILARITY_THRESHOLD = 8  # max differing bits (out of 64) to call two photos "the same"
WALLET_PATTERN = re.compile(r"^0x[0-9a-fA-F]{40}$")

# --- Clients, created once per worker and reused ----------------------------

credential = DefaultAzureCredential()
blob_service = BlobServiceClient(os.environ["PHOTOS_ACCOUNT_URL"], credential=credential)
thumbnail_queue = QueueClient(
    os.environ["QUEUE_ACCOUNT_URL"],
    os.environ["THUMBNAIL_QUEUE"],
    credential=credential,
    message_encode_policy=TextBase64EncodePolicy(),  # queue trigger expects base64
)
photos_db = (
    CosmosClient(os.environ["COSMOS_ENDPOINT"], credential=credential)
    .get_database_client(os.environ["COSMOS_DATABASE"])
    .get_container_client(os.environ["COSMOS_CONTAINER"])
)
key_vault = SecretClient(os.environ["KEY_VAULT_URL"], credential=credential)
# "common" publishes the signing keys used for every directory and for personal accounts.
jwks_client = jwt.PyJWKClient("https://login.microsoftonline.com/common/discovery/v2.0/keys")

_signer_key = None


def get_signer_key() -> str:
    """Read the API signing key from Key Vault once and keep it in memory."""
    global _signer_key
    if _signer_key is None:
        _signer_key = key_vault.get_secret(os.environ["SIGNER_SECRET_NAME"]).value.strip()
    return _signer_key


# --- Helpers -----------------------------------------------------------------


class AuthError(Exception):
    pass


def validate_token(req: func.HttpRequest) -> dict:
    """Accept only Entra access tokens issued for this app with the right scope.

    Any Microsoft account may sign in, so the issuer is not one fixed directory:
    it must be the directory named in the token itself (the "tid" claim).
    """
    header = req.headers.get("Authorization", "")
    if not header.startswith("Bearer "):
        raise AuthError("missing bearer token")
    token = header.removeprefix("Bearer ")
    try:
        signing_key = jwks_client.get_signing_key_from_jwt(token).key
        claims = jwt.decode(
            token,
            signing_key,
            algorithms=["RS256"],
            audience=CLIENT_ID,
            options={"require": ["exp", "iss", "aud", "tid"]},
        )
    except jwt.PyJWTError as error:
        raise AuthError(f"invalid token: {error}") from error
    if claims["iss"] != f"https://login.microsoftonline.com/{claims['tid']}/v2.0":
        raise AuthError("token was not issued by Microsoft Entra ID")
    if "access_as_user" not in claims.get("scp", "").split():
        raise AuthError("token is missing the access_as_user scope")
    return claims


def json_response(body, status: int = 200) -> func.HttpResponse:
    return func.HttpResponse(json.dumps(body), status_code=status, mimetype="application/json")


def perceptual_hashes(image: Image.Image) -> list[imagehash.ImageHash]:
    """pHash of the photo plus its mirror and rotations, so flipped/rotated copies are caught."""
    variants = [image, ImageOps.mirror(image)]
    for angle in (90, 180, 270):
        variants.append(image.rotate(angle, expand=True))
    return [imagehash.phash(variant) for variant in variants]


def find_similar_photo(candidate_hashes: list[imagehash.ImageHash]):
    """Return the first stored photo whose pHash is close to any variant of the new photo."""
    stored = photos_db.query_items(
        "SELECT c.id, c.owner, c.phash, c.createdAt FROM c",
        enable_cross_partition_query=True,
    )
    for record in stored:
        stored_hash = imagehash.hex_to_hash(record["phash"])
        if any(candidate - stored_hash <= SIMILARITY_THRESHOLD for candidate in candidate_hashes):
            return record
    return None


def sign_for_contract(photo_hash: bytes, wallet: str) -> str:
    """Same message the PhotoRegistry contract rebuilds: keccak256(photoHash, wallet, contract)."""
    packed = photo_hash + bytes.fromhex(wallet[2:]) + bytes.fromhex(CONTRACT_ADDRESS[2:])
    signed = Account.sign_message(encode_defunct(primitive=keccak(packed)), private_key=get_signer_key())
    return "0x" + signed.signature.hex().removeprefix("0x")


# --- POST /api/photos ---------------------------------------------------------


@app.route(route="photos", methods=["POST"])
def upload_photo(req: func.HttpRequest) -> func.HttpResponse:
    try:
        claims = validate_token(req)
    except AuthError as error:
        return json_response({"error": str(error)}, 401)

    wallet = req.headers.get("X-Wallet-Address", "")
    if not WALLET_PATTERN.match(wallet):
        return json_response({"error": "X-Wallet-Address header must be a 0x... wallet address"}, 400)

    data = req.get_body()
    if not data:
        return json_response({"error": "empty body"}, 400)
    if len(data) > MAX_UPLOAD_BYTES:
        return json_response({"error": "photo is larger than 10 MB"}, 413)

    try:
        image = Image.open(io.BytesIO(data))
        image_format = (image.format or "JPEG").lower()  # read before transpose drops it
        image = ImageOps.exif_transpose(image)
    except Exception:
        return json_response({"error": "file is not a readable image"}, 400)

    photo_hash = hashlib.sha256(data).digest()
    photo_id = "0x" + photo_hash.hex()

    # 1) Exact copy? (same bytes, any wallet)
    existing = list(
        photos_db.query_items(
            "SELECT c.owner, c.createdAt FROM c WHERE c.id = @id",
            parameters=[{"name": "@id", "value": photo_id}],
            enable_cross_partition_query=True,
        )
    )
    if existing:
        return json_response({"error": "this exact photo is already registered", "match": existing[0]}, 409)

    # 2) Edited copy? (resized, filtered, slightly cropped, mirrored, rotated)
    candidate_hashes = perceptual_hashes(image)
    similar = find_similar_photo(candidate_hashes)
    if similar:
        return json_response({"error": "a very similar photo is already registered", "match": similar}, 409)

    # 3) Store the original in the private container.
    blob_name = f"{photo_hash.hex()}.{'jpg' if image_format == 'jpeg' else image_format}"
    blob_service.get_blob_client(PHOTOS_CONTAINER, blob_name).upload_blob(data, overwrite=True)

    owner = wallet.lower()
    record = {
        "id": photo_id,
        "owner": owner,  # partition key
        "phash": str(candidate_hashes[0]),
        "blob": blob_name,
        "thumbnail": None,
        "uploadedBy": claims.get("oid"),  # user id, unique within the user's directory
        "uploadedByTenant": claims.get("tid"),
        "createdAt": datetime.now(timezone.utc).isoformat(),
    }
    photos_db.create_item(record)

    # 4) Event for the non-HTTP function.
    thumbnail_queue.send_message(json.dumps({"id": photo_id, "owner": owner, "blob": blob_name}))

    # 5) Permission slip for the blockchain: only this wallet can use it.
    return json_response({"photoHash": photo_id, "signature": sign_for_contract(photo_hash, wallet)}, 201)


# --- GET /api/photos ----------------------------------------------------------


@app.route(route="photos", methods=["GET"])
def list_photos(req: func.HttpRequest) -> func.HttpResponse:
    try:
        validate_token(req)
    except AuthError as error:
        return json_response({"error": str(error)}, 401)

    records = list(
        photos_db.query_items(
            "SELECT c.id, c.owner, c.thumbnail, c.createdAt FROM c ORDER BY c.createdAt DESC",
            enable_cross_partition_query=True,
        )
    )

    # Containers are private, so the browser gets a read-only link that expires in 1 hour.
    now = datetime.now(timezone.utc)
    expiry = now + timedelta(hours=1)
    delegation_key = blob_service.get_user_delegation_key(now - timedelta(minutes=5), expiry)
    for record in records:
        if record.get("thumbnail"):
            sas = generate_blob_sas(
                account_name=blob_service.account_name,
                container_name=THUMBNAILS_CONTAINER,
                blob_name=record["thumbnail"],
                user_delegation_key=delegation_key,
                permission=BlobSasPermissions(read=True),
                expiry=expiry,
            )
            record["thumbnailUrl"] = f"{blob_service.url}{THUMBNAILS_CONTAINER}/{record['thumbnail']}?{sas}"

    return json_response(records)


# --- Queue trigger: make a thumbnail -------------------------------------------


# "ThumbnailQueue" is an identity-based connection: the app setting
# ThumbnailQueue__queueServiceUri holds the queue address, no key is involved.
@app.queue_trigger(arg_name="message", queue_name="thumbnail-jobs", connection="ThumbnailQueue")
def make_thumbnail(message: func.QueueMessage) -> None:
    job = json.loads(message.get_body().decode("utf-8"))
    logging.info("Making thumbnail for %s", job["id"])

    original = blob_service.get_blob_client(PHOTOS_CONTAINER, job["blob"]).download_blob().readall()
    image = ImageOps.exif_transpose(Image.open(io.BytesIO(original))).convert("RGB")
    image.thumbnail((400, 400))

    output = io.BytesIO()
    image.save(output, format="JPEG", quality=85)
    thumbnail_name = f"{job['id'].removeprefix('0x')}.jpg"
    blob_service.get_blob_client(THUMBNAILS_CONTAINER, thumbnail_name).upload_blob(
        output.getvalue(), overwrite=True
    )

    try:
        record = photos_db.read_item(job["id"], partition_key=job["owner"])
    except cosmos_errors.CosmosResourceNotFoundError:
        logging.warning("Record %s not found, thumbnail stored anyway", job["id"])
        return
    record["thumbnail"] = thumbnail_name
    photos_db.replace_item(record["id"], record)
