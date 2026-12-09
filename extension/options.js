const form = document.getElementById("settings");
const urlInput = document.getElementById("serverUrl");
const tokenInput = document.getElementById("apiToken");
const statusEl = document.getElementById("status");

chrome.storage.local.get(["serverUrl", "apiToken"]).then(({ serverUrl = "", apiToken = "" }) => {
  urlInput.value = serverUrl;
  tokenInput.value = apiToken;
});

form.addEventListener("submit", async (event) => {
  event.preventDefault();
  const serverUrl = urlInput.value.trim().replace(/\/+$/, "");
  const apiToken = tokenInput.value.trim();
  await chrome.storage.local.set({ serverUrl, apiToken });
  statusEl.textContent = "Saved.";
});
