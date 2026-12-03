import { PublicClientApplication } from "https://cdn.jsdelivr.net/npm/@azure/msal-browser@4/+esm";
import { ethers } from "https://cdn.jsdelivr.net/npm/ethers@6/+esm";
import { config } from "./config.js";

const CONTRACT_ABI = [
  "function register(bytes32 photoHash, bytes signature)",
  "function records(bytes32) view returns (address owner, uint256 timestamp)",
];
const ZERO_ADDRESS = "0x0000000000000000000000000000000000000000";

const $ = (id) => document.getElementById(id);
let account = null; // signed-in Microsoft account
let wallet = null; // { address, contract } after MetaMask connects
let uploading = false; // true while one upload is in progress (blocks double clicks)

// Read-only connection to the blockchain (works without MetaMask).
const readContract = new ethers.Contract(
  config.contractAddress,
  CONTRACT_ABI,
  new ethers.JsonRpcProvider(config.readRpcUrl),
);

// --- Google Analytics 4 ---------------------------------------------------

function setupAnalytics() {
  if (!config.gaMeasurementId || config.gaMeasurementId.includes("XXXX")) return;
  const script = document.createElement("script");
  script.async = true;
  script.src = `https://www.googletagmanager.com/gtag/js?id=${config.gaMeasurementId}`;
  document.head.appendChild(script);
  window.dataLayer = window.dataLayer || [];
  window.gtag = function gtag() { window.dataLayer.push(arguments); };
  window.gtag("js", new Date());
  window.gtag("config", config.gaMeasurementId);
}

function track(eventName, params = {}) {
  if (window.gtag) window.gtag("event", eventName, params);
}

// --- Microsoft Entra ID sign-in (redirect flow) ----------------------------

const msal = new PublicClientApplication({
  auth: {
    clientId: config.clientId,
    authority: "https://login.microsoftonline.com/common", // any Microsoft account
    redirectUri: `${window.location.origin}/`,
  },
  cache: { cacheLocation: "sessionStorage" },
});

async function setupAuth() {
  await msal.initialize();
  const result = await msal.handleRedirectPromise(); // finishes a sign-in that just came back
  account = result?.account ?? msal.getAllAccounts()[0] ?? null;
  if (account) msal.setActiveAccount(account);
  updateAuthUi();
}

async function getApiToken() {
  try {
    const result = await msal.acquireTokenSilent({ scopes: [config.apiScope], account });
    return result.accessToken;
  } catch {
    await msal.acquireTokenRedirect({ scopes: [config.apiScope], account });
    throw new Error("Redirecting to sign in again...");
  }
}

function updateAuthUi() {
  const signedIn = Boolean(account);
  $("login-btn").hidden = signedIn;
  $("logout-btn").hidden = !signedIn;
  $("user-name").textContent = signedIn ? `Signed in as ${account.username}` : "";
  $("wallet-btn").disabled = !signedIn;
  $("refresh-btn").disabled = !signedIn;
  updateUploadUi();
  if (signedIn) loadGallery();
}

function updateUploadUi() {
  const ready = Boolean(account && wallet) && !uploading;
  $("file-input").disabled = !ready;
  $("upload-btn").disabled = !ready;
}

// --- MetaMask ---------------------------------------------------------------

async function connectWallet() {
  if (!window.ethereum) {
    alert("MetaMask was not found. Please install it in this browser.");
    return;
  }
  const provider = new ethers.BrowserProvider(window.ethereum);
  await provider.send("eth_requestAccounts", []);

  const network = await provider.getNetwork();
  if (ethers.toBeHex(network.chainId) !== config.chainIdHex) {
    await window.ethereum.request({
      method: "wallet_switchEthereumChain",
      params: [{ chainId: config.chainIdHex }],
    });
  }

  const signer = await new ethers.BrowserProvider(window.ethereum).getSigner();
  wallet = {
    address: await signer.getAddress(),
    contract: new ethers.Contract(config.contractAddress, CONTRACT_ABI, signer),
  };
  $("wallet-address").textContent = `Wallet: ${shortAddress(wallet.address)}`;
  $("wallet-btn").textContent = "Wallet connected";
  updateUploadUi();
}

// --- Upload: API check + signature, then on-chain registration -------------

async function uploadPhoto() {
  if (uploading) return;
  const file = $("file-input").files[0];
  if (!file) return setStatus("upload-status", "Choose a photo first.", "error");

  // Disable the button until the API call AND the MetaMask step are finished.
  uploading = true;
  updateUploadUi();
  try {
    setStatus("upload-status", "Checking the photo with the API...");
    const token = await getApiToken();
    const response = await fetch(`${config.apiBaseUrl}/photos`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${token}`,
        "X-Wallet-Address": wallet.address,
        "Content-Type": file.type || "application/octet-stream",
      },
      body: file,
    });
    const body = await response.json();

    if (response.status === 409) {
      track("upload_rejected", { reason: "duplicate" });
      const owner = body.match?.owner ? ` (first registered by ${shortAddress(body.match.owner)})` : "";
      return setStatus("upload-status", `Rejected: ${body.error}${owner}.`, "error");
    }
    if (!response.ok) throw new Error(body.error || `API error ${response.status}`);

    track("upload_photo", { file_type: file.type, size_kb: Math.round(file.size / 1024) });

    setStatus("upload-status", "Approved by the API. Confirm the transaction in MetaMask...");
    const tx = await wallet.contract.register(body.photoHash, body.signature);
    setStatus("upload-status", "Waiting for the block...");
    await tx.wait();

    track("register_onchain", { tx_hash: tx.hash });
    setStatus(
      "upload-status",
      `Registered on-chain. Transaction: ${tx.hash.slice(0, 12)}... (see the gallery)`,
      "ok",
    );
    $("file-input").value = "";
    setTimeout(loadGallery, 3000); // give the thumbnail function a moment
  } catch (error) {
    setStatus("upload-status", `Error: ${error.shortMessage || error.message}`, "error");
  } finally {
    uploading = false;
    updateUploadUi();
  }
}

// --- Verify: hash the file locally and ask the blockchain -------------------

async function verifyPhoto() {
  const file = $("verify-input").files[0];
  if (!file) return;
  setStatus("verify-status", "Calculating fingerprint...");
  const digest = await crypto.subtle.digest("SHA-256", await file.arrayBuffer());
  const photoHash = ethers.hexlify(new Uint8Array(digest));

  const [owner, timestamp] = await readContract.records(photoHash);
  track("verify_photo", { registered: owner !== ZERO_ADDRESS });
  if (owner === ZERO_ADDRESS) {
    setStatus("verify-status", "Not registered: this exact file is not on the blockchain.", "error");
  } else {
    const date = new Date(Number(timestamp) * 1000).toLocaleString();
    setStatus("verify-status", `Registered by ${owner} on ${date}.`, "ok");
  }
}

// --- Gallery: database records + ownership read from the chain -------------

async function loadGallery() {
  const gallery = $("gallery");
  gallery.textContent = "Loading...";
  try {
    const token = await getApiToken();
    const response = await fetch(`${config.apiBaseUrl}/photos`, {
      headers: { Authorization: `Bearer ${token}` },
    });
    const photos = await response.json();
    if (!response.ok) throw new Error(photos.error || `API error ${response.status}`);

    gallery.textContent = photos.length ? "" : "No photos yet.";
    for (const photo of photos) gallery.appendChild(await renderPhoto(photo));
  } catch (error) {
    gallery.textContent = `Could not load the gallery: ${error.message}`;
  }
}

async function renderPhoto(photo) {
  const card = document.createElement("div");
  card.className = "photo";

  if (photo.thumbnailUrl) {
    const img = document.createElement("img");
    img.src = photo.thumbnailUrl;
    img.alt = "photo thumbnail";
    card.appendChild(img);
  } else {
    const placeholder = document.createElement("div");
    placeholder.className = "placeholder";
    placeholder.textContent = "Thumbnail is being made...";
    card.appendChild(placeholder);
  }

  const meta = document.createElement("div");
  meta.className = "meta";
  const [owner, timestamp] = await readContract.records(photo.id);
  if (owner === ZERO_ADDRESS) {
    meta.textContent = `Not on-chain yet (uploaded by ${shortAddress(photo.owner)})`;
  } else {
    const date = new Date(Number(timestamp) * 1000).toLocaleString();
    meta.innerHTML = "";
    meta.append("On-chain owner: ");
    const link = document.createElement("a");
    link.href = `${config.explorerUrl}/address/${owner}`;
    link.target = "_blank";
    link.rel = "noopener";
    link.textContent = shortAddress(owner);
    meta.append(link, ` - ${date}`);
  }
  card.appendChild(meta);
  return card;
}

// --- Small helpers ------------------------------------------------------------

function shortAddress(address) {
  return `${address.slice(0, 6)}...${address.slice(-4)}`;
}

function setStatus(id, text, kind = "") {
  const element = $(id);
  element.textContent = text;
  element.className = `status ${kind}`;
}

// --- Wire up the page ---------------------------------------------------------

$("login-btn").addEventListener("click", () => msal.loginRedirect({ scopes: [config.apiScope] }));
$("logout-btn").addEventListener("click", () => msal.logoutRedirect({ account }));
$("wallet-btn").addEventListener("click", () => connectWallet().catch((e) => alert(e.message)));
$("upload-btn").addEventListener("click", uploadPhoto);
$("verify-input").addEventListener("change", () =>
  verifyPhoto().catch((e) => setStatus("verify-status", `Error: ${e.message}`, "error")),
);
$("refresh-btn").addEventListener("click", loadGallery);

setupAnalytics();
setupAuth().catch((error) => alert(`Sign-in setup failed: ${error.message}`));
