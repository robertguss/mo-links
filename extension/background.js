function flashBadge(tabId, text, color) {
  chrome.action.setBadgeBackgroundColor({ tabId, color });
  chrome.action.setBadgeText({ tabId, text });
  setTimeout(() => chrome.action.setBadgeText({ tabId, text: "" }), 2500);
}

async function saveTab(tab) {
  if (!tab || !tab.id || !tab.url || !/^https?:\/\//i.test(tab.url)) {
    if (tab && tab.id) flashBadge(tab.id, "ERR", "#991b1b");
    return;
  }
  const { serverUrl = "", apiToken = "" } = await chrome.storage.local.get(["serverUrl", "apiToken"]);
  const base = serverUrl.trim().replace(/\/+$/, "");
  const token = apiToken.trim();
  if (!base || !token) {
    flashBadge(tab.id, "CFG", "#92400e");
    chrome.runtime.openOptionsPage();
    return;
  }
  try {
    const res = await fetch(`${base}/api/save`, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "Authorization": `Bearer ${token}`
      },
      body: JSON.stringify({ url: tab.url, title: tab.title || "" })
    });
    if (!res.ok) {
      flashBadge(tab.id, String(res.status), "#991b1b");
      return;
    }
    const data = await res.json();
    flashBadge(tab.id, data.duplicate ? "DUP" : "OK", data.duplicate ? "#1e40af" : "#166534");
  } catch {
    flashBadge(tab.id, "ERR", "#991b1b");
  }
}

chrome.action.onClicked.addListener(saveTab);
