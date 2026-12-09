# Photo Ownership Gallery

A small multi-cloud web app (CSE415 term project). Users sign in with Microsoft
Entra ID, upload a photo, and record "I had this photo first" on the Ethereum
Sepolia test network. The API refuses exact copies **and** edited copies
(resized, filtered, mirrored, rotated) of photos that are already registered.

- Live site: https://dx1kfbrtdawx0.cloudfront.net (taken down after the demo)
- Demo video: https://www.youtube.com/watch?v=bw35DDbIIqQ
- Clouds: **AWS** (website) + **Azure** (API, data, identity, secrets)
- Everything in the clouds is created with **Terraform** and deployed by **GitHub Actions** using **OIDC** (no stored cloud keys).

## Architecture

```mermaid
flowchart LR
    user([User's browser<br/>+ MetaMask])

    subgraph AWS
        cf[CloudFront<br/>HTTPS + cache]
        s3[(S3 bucket<br/>private, website files)]
        cf -- Origin Access Control --> s3
    end

    subgraph Azure
        entra[Entra ID<br/>app registration]
        func[Function App - Flex Consumption<br/>HTTP API: POST / GET /api/photos]
        thumb[Function: make_thumbnail<br/>queue trigger]
        blob[(Blob Storage, private<br/>photos / thumbnails)]
        queue[[Storage Queue<br/>thumbnail-jobs]]
        cosmos[(Cosmos DB<br/>free tier)]
        kv[Key Vault<br/>API signing key]
        appi[Application Insights<br/>+ Log Analytics]
    end

    chain[(Sepolia blockchain<br/>PhotoRegistry contract)]
    ga[Google Analytics 4]

    user -- 1. loads site --> cf
    user -- 2. sign in --> entra
    user -- 3. photo + access token --> func
    func -- validate JWT --> entra
    func --> blob
    func --> cosmos
    func -- read key --> kv
    func -- 4. message --> queue
    queue -- triggers --> thumb
    thumb --> blob
    thumb --> cosmos
    user -- 5. register with API signature --> chain
    user -- custom events --> ga
    func -. logs .-> appi
```

### Request flow

1. The browser loads the static site from **CloudFront** (AWS). The S3 bucket is private; only this CloudFront distribution may read it.
2. The user signs in with **Entra ID** (MSAL, redirect flow) and gets an access token for the scope `api://<client-id>/access_as_user`.
3. `POST /api/photos` on **Azure Functions**:
   - validates the token (signature via Entra's JWKS, audience, issuer, `access_as_user` scope),
   - computes SHA-256 (exact copy) and perceptual hashes of the photo, its mirror and its 90/180/270 rotations (edited copy) and compares them with **Cosmos DB**,
   - stores the original in a **private Blob container**, writes the record to Cosmos DB,
   - puts a message on the **storage queue**,
   - signs `keccak256(photoHash, wallet, contract)` with a key read from **Key Vault** and returns the signature.
4. The **queue-triggered function** (event-driven, not HTTP) makes a 400 px thumbnail and updates the record.
5. The user's MetaMask sends `register(photoHash, signature)` to the **PhotoRegistry** contract. The contract accepts it only if the signature comes from the API's key, so nobody can register a photo the API rejected.
6. `GET /api/photos` returns the gallery with **1-hour read-only links** (user delegation SAS) to the private thumbnails. The browser reads the on-chain owner of each photo directly from Sepolia.
7. **GA4** receives the custom events `upload_photo`, `register_onchain`, `upload_rejected` and `verify_photo`.

## Why each part is on that cloud

| Component | Cloud / service | Reason |
|---|---|---|
| Static website | AWS S3 + CloudFront | CloudFront has an always-free tier (1 TB, 10 M requests / month), gives HTTPS without a domain, and Origin Access Control keeps the bucket fully private. |
| Sign-in | Azure Entra ID | Required by the brief. Open to any Microsoft account (work/school accounts of any directory and personal accounts); the API checks every token's signature, audience (`api://<client id>`), scope (`access_as_user`) and that the issuer is the directory named in the token. |
| Backend API | Azure Functions (Flex Consumption) | Scales to zero (pay per use, monthly free grant) and has a **managed identity**, so it reaches Blob, Queue, Cosmos DB and Key Vault without any keys or connection strings. |
| Event-triggered function | Azure Functions queue trigger | Lives next to the API and the queue, same identity. (Flex Consumption has no classic polling blob trigger, so the upload drops a queue message instead.) |
| Database | Azure Cosmos DB (free tier) | Free 1000 RU/s and 25 GB; JSON documents fit the photo records; key-based access is disabled, only Entra identities can use it. |
| Object storage | Azure Blob Storage | Private containers; the browser only gets short-lived, read-only, identity-signed links. |
| Secrets | Azure Key Vault (RBAC) | Holds the API signing key; the Function App may only *read* secrets. |
| Monitoring | Application Insights + Log Analytics | Function logs and errors; daily cap of 0.5 GB keeps the cost near zero. |
| Terraform state | AWS S3 (AWS + bootstrap stacks), Azure Storage (Azure stack) | Each stack keeps its state in its own cloud, encrypted, with locking. |

**How the clouds talk to each other:** the site served by AWS calls the API on Azure (Azure CORS allows only the CloudFront origin); Entra ID only redirects back to the CloudFront address; the CloudFront URL (an output of the AWS stack) is an input of the Azure stack; one GitHub Actions pipeline deploys both clouds.

## Security

- **No secrets in the repository or in its history.** `.gitignore` blocks keys, `.env`, `*.tfvars`, state files and `local.settings.json`.
- **No stored cloud credentials in GitHub.** GitHub Actions signs in with OIDC: an AWS IAM role and an Entra app with federated credentials accept only tokens of this repository (immutable subject `repo:dp-end@116250570/photo-ownership-gallery@1481077992`), only for the `main` branch and pull requests.
- **Least privilege for CI:** the AWS role can only use the AWS stack's state, the website bucket and CloudFront (no IAM). The Azure identity has rights only inside `rg-photo-gallery` and on the state storage account; in Entra it can only change the app it owns. CI cannot change its own permissions: those live in `infra/bootstrap`, which only a person runs.
- **No keys between Azure services:** the Function App uses its managed identity; Cosmos DB key auth is disabled; app settings contain only addresses.
- **The signing key** never enters Terraform state; it is uploaded once to Key Vault by hand.
- **Private storage:** S3 bucket behind CloudFront OAC; Blob containers are private, images are shown through 1-hour read-only SAS links signed with a user delegation key (no account key).

## Repository layout

```
api/                 Azure Functions app (Python 3.12, v2 programming model)
frontend/            Static site: MSAL sign-in, MetaMask, GA4 (deployed to S3)
contracts/           PhotoRegistry.sol (deployed to Sepolia with Remix)
infra/aws/           Terraform: S3 + CloudFront                (state: S3)
infra/azure/         Terraform: everything on Azure + Entra app (state: Azure Storage)
infra/bootstrap/     Terraform: OIDC identities for GitHub    (state: S3, run by a person only)
.github/workflows/   pr.yml (checks + plan), deploy.yml (apply + deploy)
```

## CI/CD (GitHub Actions)

| Workflow | When | What it does |
|---|---|---|
| `pr.yml` | Pull request into `main` | `terraform fmt -check`, `terraform validate` (3 stacks), Python syntax check, then `terraform plan` for AWS and Azure. The plans are shown on the run's summary page. Nothing is changed. |
| `deploy.yml` | Push / merge to `main` (or manual run) | `terraform apply` for AWS and Azure, uploads `frontend/` to S3 and invalidates CloudFront, zips `api/` and deploys it to the Function App (remote build). |

GitHub repository **variables** (not secrets, they are only identifiers):
`AWS_ROLE_ARN`, `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`, `SECRETS_ADMIN_OBJECT_ID`.

## Deploying from scratch

Tools: Terraform ≥ 1.10, AWS CLI, Azure CLI, GitHub CLI, Python 3.12, MetaMask.

1. **State backends (manual, once).**
   ```bash
   aws s3api create-bucket --bucket photogallery-tfstate-<account-id> --region eu-north-1 \
     --create-bucket-configuration LocationConstraint=eu-north-1
   aws s3api put-bucket-versioning --bucket photogallery-tfstate-<account-id> \
     --versioning-configuration Status=Enabled
   az group create -n rg-photogallery-tfstate -l westeurope
   az storage account create -n <name> -g rg-photogallery-tfstate -l northeurope --sku Standard_LRS \
     --min-tls-version TLS1_2 --allow-blob-public-access false
   az storage container create -n tfstate --account-name <name> --auth-mode login
   ```
   Give yourself *Storage Blob Data Contributor* on the state account, and register the resource providers once:
   `az provider register --namespace Microsoft.Storage` (also `Microsoft.Web`, `Microsoft.DocumentDB`, `Microsoft.KeyVault`, `Microsoft.OperationalInsights`, `Microsoft.Insights`).
2. **AWS stack:** `cd infra/aws && terraform init && terraform apply`. Note `cloudfront_url`.
3. **Contract:** create a signer key locally (never committed), deploy `contracts/PhotoRegistry.sol` to Sepolia with the signer's address as `apiSigner` (Remix + MetaMask).
4. **Azure stack:**
   ```bash
   export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)
   export TF_VAR_secrets_admin_object_id=$(az ad signed-in-user show --query id -o tsv)
   cd infra/azure && terraform init && terraform apply   # set frontend_origin / contract_address if they differ
   ```
5. **Signing key into Key Vault (manual, once):**
   `az keyvault secret set --vault-name <key_vault_name> --name api-signer-key --file <key-file> --output none`
6. **Frontend config:** put the Azure outputs (`entra_client_id`, `api_scope`, `api_base_url`), the contract address and the GA4 measurement id into `frontend/config.js`.
7. **CI identities and budgets:** `cd infra/bootstrap && terraform init && terraform apply` (remove the `import` block in `budgets.tf` on a fresh account), then add its four outputs plus `SECRETS_ADMIN_OBJECT_ID` as GitHub repository variables (`gh variable set ...`).
8. **Deploy:** push to `main` (or open a PR first). `deploy.yml` applies both stacks and uploads the site and the API.

### Tear down

```bash
cd infra/bootstrap && terraform destroy   # first: it reads the app resource group and the gallery app
cd ../azure && terraform destroy
cd ../aws && terraform destroy
```
Then delete the state bucket / state resource group, the IAM user's access key, and the local signer key file.

## Manual steps and why they are not in Terraform

| Step | Why manual |
|---|---|
| Terraform state bucket (S3) and state storage account (Azure) | Chicken-and-egg: Terraform needs the backend before it can store any state. |
| Azure resource provider registration | Once per subscription; CI has no subscription-wide rights on purpose (`resource_provider_registrations = "none"`). |
| `infra/bootstrap` apply | It creates CI's own identities and permissions. If CI ran it, CI could raise its own rights. |
| Signing key upload to Key Vault | A secret created by Terraform would be stored in plain text in the state file. |
| Contract deployment (Remix) | Blockchain, not a cloud resource; done once with the developer's wallet. |
| GitHub repository variables | Setting them from Terraform needs a GitHub personal access token, i.e. one more long-lived secret. |
| GA4 property and web stream | Created in the Google Analytics UI; the measurement id is public and lives in `frontend/config.js`. |
| Cloud accounts, CLI admin user, MetaMask wallet, Sepolia test ETH | Personal account setup. |
| Deleting a half-created Cosmos DB account (one time) | The first attempt in `northeurope` failed for lack of capacity and left a broken account; it was removed with `az cosmosdb delete` and the stack moved Cosmos DB to `swedencentral`. |

## Cost

### Estimate (project period, light test traffic)

| Service | Pricing used | Expected |
|---|---|---|
| CloudFront | Always-free 1 TB + 10 M requests / month | $0 |
| S3 (site + Terraform state) | A few KB / MB | < $0.01 |
| Azure Functions Flex Consumption | Monthly free grant of executions and GB-s | $0 |
| Cosmos DB | Free tier (1000 RU/s, 25 GB); container uses 400 RU/s | $0 |
| Blob Storage + Queue (LRS) | Cents per GB, few MB stored | < $0.05 |
| Key Vault | $0.03 per 10,000 operations | < $0.01 |
| Log Analytics / Application Insights | First 5 GB / month free, capped at 0.5 GB / day | $0 |
| Entra ID, GA4, Sepolia | Free | $0 |
| **Total** | | **< $1** (limit: $30) |

### Budget alerts

Both accounts have a **$5 / month budget**, created by Terraform in `infra/bootstrap/budgets.tf`. An e-mail is sent when 80 % is actually spent and when the forecast for the month goes over 100 %.

| Cloud | Budget |
|---|---|
| AWS | `photo-gallery-monthly` (AWS Budgets) |
| Azure | `cloudHomework` (subscription budget; first made in the portal, then imported into Terraform with an `import` block) |

### Real cost (December 2026, after building and testing everything)

AWS Cost Explorer: **$0.00**

![AWS cost](docs/cost-aws.png)

Azure billing account: **$0.00**

![Azure cost](docs/cost-azure.png)

## Analytics (GA4)

Custom events sent from `frontend/app.js`:

| Event | When | Parameters |
|---|---|---|
| `upload_photo` | API accepted a photo | `file_type`, `size_kb` |
| `register_onchain` | Blockchain transaction confirmed | `tx_hash` |
| `upload_rejected` | API refused a copy (HTTP 409) | `reason` |
| `verify_photo` | Someone checked a file | `registered` |

GA4 realtime report with the custom events:

![GA4 realtime](docs/ga4-realtime.png)

## Contributions

| Member | Work |
|---|---|
| Habib Vural | Everything (single-member project): idea and design, smart contract, Azure Functions API and thumbnail function, frontend, Terraform for AWS / Azure / bootstrap, GitHub Actions CI/CD with OIDC, GA4, README and demo video. |
