// Public settings for the browser app. None of these are secrets:
// they are identifiers and addresses that every visitor can see anyway.
export const config = {
  // Microsoft Entra ID (outputs of infra/azure)
  tenantId: "c0708742-a00e-45ee-8c3d-f56a497fc2b3",
  clientId: "32dc8e81-eaff-4e62-9e7d-36f0ca5322e2",
  apiScope: "api://32dc8e81-eaff-4e62-9e7d-36f0ca5322e2/access_as_user",

  // Azure Functions API (output of infra/azure)
  apiBaseUrl: "https://func-photo-gallery-404bb5be.azurewebsites.net/api",

  // Blockchain: PhotoRegistry on Sepolia
  contractAddress: "0xCcc5067Cf1abeAeeF71e5Be283c89A539452808d",
  chainIdHex: "0xaa36a7", // 11155111 = Sepolia
  readRpcUrl: "https://ethereum-sepolia-rpc.publicnode.com", // read-only, no wallet needed
  explorerUrl: "https://sepolia.etherscan.io",

  // Google Analytics 4 measurement id (G-XXXXXXXXXX). Leave as is to disable.
  gaMeasurementId: "G-XXXXXXXXXX",
};
