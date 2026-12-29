// WinDeck Frontend Application Logic

let appState = {
  pages: [],
  selectedPageId: null,
  status: "disconnected",
  connectedDeviceName: null,
  computerName: "WinDeck PC",
  showRunningApps: true,
  showBrowserControl: true,
  controlsLibrary: [],
  installedApps: [],
};

const columns = 5;
let rows = 2;
let runMode = false;
let libraryHidden = false;
let copiedKey = null;
let etag = null;
let selectedSlotIndex = -1;
let activeTab = "controls";
let libraryFilter = "";
let configureAction;

// -----------------------------------------------------------------------------
// DOM Elements
// -----------------------------------------------------------------------------
const statusDot = document.getElementById("statusDot");
const statusText = document.getElementById("statusText");
const deviceName = document.getElementById("deviceName");
const devicesDialog = document.getElementById("devicesDialog");

const pagesList = document.getElementById("pagesList");
const btnAddPage = document.getElementById("btnAddPage");
const chkRunningApps = document.getElementById("chkRunningApps");
const chkBrowserControl = document.getElementById("chkBrowserControl");
const hostInfo = document.getElementById("hostInfo");

const activePageTitle = document.getElementById("activePageTitle");
const activePageBadge = document.getElementById("activePageBadge");
const btnRenamePage = document.getElementById("btnRenamePage");
const btnDeletePage = document.getElementById("btnDeletePage");
const btnToggleLibrary = document.getElementById("btnToggleLibrary");

const deckGrid = document.getElementById("deckGrid");
const libraryDrawer = document.getElementById("libraryDrawer");
const librarySearch = document.getElementById("librarySearch");
const drawerContent = document.getElementById("drawerContent");
const tabButtons = document.querySelectorAll(".tab-btn");

const editModal = document.getElementById("editModal");
const btnCloseModal = document.getElementById("btnCloseModal");
const modalSlotIndex = document.getElementById("modalSlotIndex");
const modalTileLabel = document.getElementById("modalTileLabel");
const modalTileInfo = document.getElementById("modalTileInfo");
const btnModalSave = document.getElementById("btnModalSave");
const btnModalClearSlot = document.getElementById("btnModalClearSlot");

// -----------------------------------------------------------------------------
// Initialization & Polling
// -----------------------------------------------------------------------------
async function init() {
  document.querySelectorAll("[data-ui-icon]").forEach(el => { el.innerHTML = uiIcon(el.dataset.uiIcon); });
  setupEventListeners();
  setupMarketplace();
  await fetchState();
  setInterval(fetchState, 1200); // Live poll updates
}

let polling = false;
let adjustingMixer = false;
document.addEventListener("pointerup", () => { adjustingMixer = false; });
document.addEventListener("pointercancel", () => { adjustingMixer = false; });
window.addEventListener("blur", () => { adjustingMixer = false; });
async function fetchState() {
  if (polling || requestsInFlight || tileDrag || adjustingMixer || document.querySelector("dialog[open]:not(#devicesDialog)")) return;
  polling = true;
  const requestRevision = revision;
  try {
    const headers = {"X-WinDeck-Library":appState.libraryVersion || "",
      "X-WinDeck-Layout":appState.layoutVersion || "",
      "X-WinDeck-Preview":runMode && !document.hidden ? String(rows) : "0"};
    if (etag) headers["If-None-Match"] = etag;
    const res = await fetch("/api/state", {headers});
    if (res.status === 304) return;
    if (!res.ok) throw new Error("Dashboard unavailable");
    const data = await res.json();
    if (requestRevision !== revision || tileDrag || adjustingMixer || document.querySelector("dialog[open]:not(#devicesDialog)")) return;
    etag = res.headers.get("ETag");
    applyState(data);
  } catch (err) {
    if (requestRevision !== revision) return;
    etag = null;
    applyState({...appState, status: "offline", connectedDeviceName: null, phonePageId: null, dockAddress: null,
      connectedClientID: null, availablePhones: [], pairing: null});
  } finally {
    polling = false;
  }
}

async function postApi(endpoint, body = {}) {
  requestsInFlight++;
  revision++;
  try {
    const res = await fetch(endpoint, {
      method: "POST",
      headers: { "Content-Type": "application/json", "X-WinDeck-Library":appState.libraryVersion || "" },
      body: JSON.stringify(body),
    });
    const data = await res.json();
    if (!res.ok || data.success === false) {
      showToast(data.error || "WinDeck could not complete that action.");
      return false;
    }
    if (data.state) {
      etag = null;
      applyState(data.state);
    }
    return true;
  } catch (err) {
    console.error("API error:", err);
    showToast("WinDeck is unavailable. Try again shortly.");
    return false;
  } finally {
    requestsInFlight--;
  }
}

// -----------------------------------------------------------------------------
// Rendering
// -----------------------------------------------------------------------------
let hasLoaded = false;
let requestsInFlight = 0;
let revision = 0;

function applyState(next) {
  const previous = appState;
  if (next.libraryVersion && next.libraryVersion === previous.libraryVersion) next = {...previous, ...next};
  const changed = (...keys) => !hasLoaded || keys.some(key =>
    previous[key] !== next[key] && JSON.stringify(previous[key]) !== JSON.stringify(next[key]));
  appState = next;
  document.getElementById("saveError").hidden = !next.saveError;
  renderConnection();
  if (changed("availablePhones", "trustedDevices", "pairing", "connectedClientID", "dockAddress")) renderDevices();
  if (changed("gridRows") || (next.status === "connected" && previous.status !== "connected")) {
    rows = next.gridRows || 2;
  }
  if (changed("selectedPageId")) {
    selectedSlotIndex = -1;
    document.getElementById("keyOptions").open = false;
  }
  if (hasLoaded && next.actionError && next.actionError.id !== previous.actionError?.id) showToast(next.actionError.message);
  const layoutChanged = changed("layoutVersion", "selectedPageId", "gridRows", "status");
  if (layoutChanged || changed("phonePageId")) renderPages();
  if (layoutChanged || changed("keyStates")) renderGrid();
  if (changed("controlsLibrary", "installedApps", "websitesLibrary", "keyboardBacklight")) renderLibrary();
  hasLoaded = true;
}

function renderConnection() {
  hostInfo.textContent = `${appState.computerName || "WinDeck PC"} · Windows Beta`;
  document.getElementById("appVersion").textContent = appState.appVersion ? `v${appState.appVersion}` : "";

  document.getElementById("disconnectDevice").style.display = appState.status === "connected" ? "" : "none";
  if (appState.status === "connected") {
    statusDot.className = "status-dot connected";
    if (statusText.textContent !== "Connected") statusText.textContent = "Connected";
    deviceName.textContent = appState.connectedDeviceName || "Mobile Device";
  } else if (appState.status === "waiting") {
    statusDot.className = "status-dot";
    if (statusText.textContent !== "Waiting for phone…") statusText.textContent = "Waiting for phone…";
    deviceName.textContent = "Open Devices to pair";
  } else {
    statusDot.className = "status-dot disconnected";
    statusText.textContent = appState.status === "offline" ? "Dashboard offline" : "Phone service offline";
    deviceName.textContent = "No phone connected";
  }

  const connected = appState.status === "connected";
  const waiting = appState.status === "waiting";
  const sync = document.getElementById("btnSync");
  sync.disabled = !connected || !appState.hasPhoneKeys;
  sync.title = !connected ? "Connect a phone in Devices." :
    !appState.hasPhoneKeys ? "Add a key that fits your phone layout first." : "Open this page on your phone.";
  document.getElementById("keyboardStatus").textContent = appState.keyboardBacklight?.message || "Checking keyboard-light support…";
  document.getElementById("keyboardSupportedNote").hidden = !appState.keyboardBacklight?.supported;
  document.getElementById("bonjourStatus").textContent = connected ? "Connected to your phone" : waiting ? "Ready for connections" : statusText.textContent;

  document.getElementById("chkOBS").checked = appState.showOBS;
  document.getElementById("chkDiscord").checked = appState.showDiscord;
  document.getElementById("obsStatus").textContent = appState.obsStatus || "";
  document.getElementById("chkLogin").checked = appState.launchAtLogin;
  chkRunningApps.checked = appState.showRunningApps;
  chkBrowserControl.checked = appState.showBrowserControl;
}

function renderDevices() {
  const phones = appState.availablePhones || [];
  const pairing = appState.pairing;
  document.getElementById("nearbyCount").textContent = `${phones.length} nearby`;
  document.getElementById("devicesEmpty").hidden = phones.length > 0;
  document.getElementById("devicePairing").hidden = !pairing;
  document.getElementById("pairingDescription").textContent = pairing
    ? pairing.code ? `Tap Scan QR on ${pairing.name}.` : `Verifying ${pairing.name}…` : "";
  document.getElementById("comparePairing").hidden = !pairing?.digits;
  document.getElementById("comparisonDigits").textContent = pairing?.digits || "";
  const confirm = document.getElementById("confirmPairing");
  confirm.hidden = !!pairing?.confirmed;
  if (pairing?.digits) {
    document.getElementById("pairingDescription").textContent = pairing.confirmed
      ? "Confirm on your phone or tablet." : "Do the codes match on both devices?";
    confirm.onclick = () => postApi("/api/confirm_pairing", {id: pairing.id, digits: pairing.digits});
  }
  const qr = document.getElementById("pairingQR");
  qr.hidden = !pairing?.qr;
  if (pairing?.qr) qr.src = pairing.qr;
  else qr.removeAttribute("src");
  const manual = document.getElementById("manualPairing");
  manual.hidden = !pairing?.code;
  if (!pairing?.code) manual.open = false;
  document.getElementById("devicePairingCode").textContent = pairing?.code || "";

  const makeButton = (label, type, action) => {
    const button = document.createElement("button");
    button.type = "button";
    button.className = `btn btn-${type}`;
    button.textContent = label;
    button.onclick = action;
    return button;
  };

  const nearbyList = document.getElementById("nearbyPhones");
  const trustedList = document.getElementById("trustedPhones");
  nearbyList.replaceChildren();
  trustedList.replaceChildren();
  for (const phone of phones) {
    const row = document.createElement("div");
    row.className = "device-row";
    const copy = document.createElement("div");
    const name = document.createElement("strong");
    name.textContent = phone.name;
    const address = document.createElement("small");
    address.textContent = phone.address;
    copy.append(name, address);
    const select = makeButton(phone.trusted ? "Connect" : "Pair", "primary",
      () => postApi("/api/select_phone", {id: phone.id}));
    select.disabled = pairing?.id === phone.id;
    row.append(copy, select);
    if (phone.trusted) {
      const again = makeButton("Pair again", "secondary",
        () => postApi("/api/select_phone", {id: phone.id, pairAgain: true}));
      again.disabled = select.disabled;
      row.append(again);
    }
    nearbyList.append(row);
  }
  for (const phone of appState.trustedDevices || []) {
    const row = document.createElement("div");
    row.className = "device-row";
    const name = document.createElement("span");
    name.textContent = phone.clientID === appState.connectedClientID
      ? `${phone.deviceName} · Connected` : phone.deviceName;
    if (phone.clientID === appState.connectedClientID && appState.dockAddress) {
      const hint = document.createElement("small");
      hint.textContent = "Stream Deck · Add Network Device → Add Manually → " + appState.dockAddress;
      name.append(hint);
    }
    const forget = makeButton("Forget", "secondary", () => postApi("/api/forget_device", {clientId: phone.clientID}));
    row.append(name, forget);
    trustedList.append(row);
  }
  if (!trustedList.childElementCount) trustedList.textContent = "No trusted phones yet.";
}

function activePage() {
  return appState.pages.find(page => page.id === appState.selectedPageId) || appState.pages[0];
}

function keyTarget(slotIndex = selectedSlotIndex) {
  const page = activePage();
  return {pageId:page.id, slotIndex, expectedTileId:page.tiles[slotIndex]?.id || null};
}

function selectKey(index) {
  selectedSlotIndex = index;
  const tile = activePage().tiles[index];
  deckGrid.querySelector(".selected")?.classList.remove("selected");
  document.getElementById("keyOptions").hidden = index < 0;
  document.getElementById("drawerTip").textContent = index < 0
    ? "This layout is full. Select a key to replace it or choose a larger layout."
    : `Click an action to ${tile ? "replace" : "fill"} key ${index + 1}, or drag it onto any key.`;
  if (index < 0) return;
  deckGrid.children[index]?.classList.add("selected");
  document.getElementById("keyMenu").textContent = `Key ${index + 1} ▾`;
  document.getElementById("copyKey").disabled = document.getElementById("editKey").disabled = !tile;
  document.getElementById("pasteKey").disabled = !copiedKey;
  document.getElementById("createFolder").disabled = !!tile;
  document.getElementById("pageLink").disabled = !appState.pages.some(p => !p.readOnly && p.id !== activePage().id);
  document.getElementById("multiAction").textContent = tile?.tileType.type === "multiAction" ? "Edit steps…" : "Multi Action…";
}

function cellsFor(page) {
  const capacity = rows * columns;
  const used = new Set();
  return Array.from({length: capacity}, (_, i) => {
    if (used.has(i)) return null;
    const span = page.tiles[i]?.span;
    const wide = span === "wide" || span === "large";
    const tall = span === "tall" || span === "large";
    const extra = [];
    if (wide) extra.push(i + 1);
    if (tall) extra.push(i + columns);
    if (wide && tall) extra.push(i + columns + 1);
    const fits = (!wide || i % columns < columns - 1) && extra.every(j => j < capacity && !page.tiles[j] && !used.has(j));
    if (fits) extra.forEach(j => used.add(j));
    return {width: fits && wide ? 2 : 1, height: fits && tall ? 2 : 1};
  });
}

function firstEmptyKey() {
  const page = activePage();
  return cellsFor(page).findIndex((cell, i) => cell && !page.tiles[i]);
}

async function assignFromLibrary(tileType, name, customLabel) {
  if (selectedSlotIndex < 0) {
    showToast("Select a key to replace first.");
    return false;
  }
  const target = keyTarget();
  if (!await postApi("/api/set_tile", {...target, tileType, customLabel})) return false;
  if (activePage().id === target.pageId && selectedSlotIndex === target.slotIndex) selectKey(firstEmptyKey());
  showToast(`${name} assigned to key ${target.slotIndex + 1}`);
  return true;
}

function refreshDeck() {
  renderPages();
  renderGrid();
}

function renderPages() {
  const focusedPage = document.activeElement?.dataset.pageId;
  pagesList.replaceChildren();
  const dynamic = document.getElementById("dynamicPagesList");
  dynamic.replaceChildren();
  const capacity = rows * columns;
  document.documentElement.style.setProperty("--columns", columns);
  appState.pages.forEach(page => {
    const count = page.tiles.slice(0, capacity).filter(Boolean).length;
    const cells = cellsFor(page);
    const item = document.createElement("button");
    item.dataset.pageId = page.id;
    item.className = `page-item ${page.id === appState.selectedPageId ? "active" : ""}`;
    item.setAttribute("aria-current", page.id === appState.selectedPageId ? "page" : "false");
    const icon = page.readOnly ? uiIcon(page.name.includes("Discord") ? "chat" : page.name.includes("OBS") ? "record" : "apps") :
      `<span class="page-grid-icon" aria-hidden="true">${Array.from({length:capacity}, (_,i) => `<i class="${page.tiles[i] || !cells[i] ? "filled" : ""}"></i>`).join("")}</span>`;
    item.innerHTML = `${icon}<span class="page-item-copy"><span class="page-name">${escapeHtml(page.name)}</span><span class="page-item-badge">${page.readOnly ? "Live page" : `${count} of ${cells.filter(Boolean).length} keys`}</span></span>`;
    if (page.id === appState.phonePageId) {
      item.insertAdjacentHTML("beforeend", uiIcon("phone"));
      item.setAttribute("aria-label", page.name + ", on phone");
      item.title = "On phone";
    }
    item.onclick = () => postApi("/api/select_page", {pageId:page.id});
    (page.readOnly ? dynamic : pagesList).append(item);
  });
  if (focusedPage) {
    Array.from(document.querySelectorAll(".page-item")).find(el => el.dataset.pageId === focusedPage)?.focus({preventScroll:true});
  }
  document.getElementById("dynamicPagesLabel").hidden = !dynamic.childElementCount;
  const page = activePage();
  if (!page) return;
  const running = runMode || page.readOnly;
  activePageTitle.textContent = page.name;
  const hidden = page.tiles.slice(capacity).filter(Boolean).length;
  activePageBadge.textContent = page.readOnly ? "Live controls from your computer" : running ? "Press a key to run it" :
    `${page.tiles.slice(0, capacity).filter(Boolean).length} of ${cellsFor(page).filter(Boolean).length} keys${hidden ? " · " + hidden + " hidden by layout" : " · Drag or click to assign"}`;
  document.getElementById("editMode").disabled = page.readOnly;
  document.getElementById("editMode").setAttribute("aria-pressed", !running);
  document.getElementById("runMode").setAttribute("aria-pressed", running);
  document.getElementById("runMode").disabled = page.readOnly;
  document.getElementById("keyOptions").hidden = running;
  document.getElementById("gridRows").value = rows;
  document.getElementById("btnTriggers").disabled = document.getElementById("duplicatePage").disabled = page.readOnly;
  btnDeletePage.disabled = page.readOnly || appState.pages.filter(p => !p.readOnly).length < 2;
  btnRenamePage.disabled = page.readOnly;
  btnToggleLibrary.disabled = running;
  libraryDrawer.hidden = running || libraryHidden;
  const position = appState.pages.indexOf(page);
  document.getElementById("prevPage").disabled = position === 0;
  document.getElementById("nextPage").disabled = position === appState.pages.length - 1;
  document.getElementById("pagePosition").textContent = `${position + 1} / ${appState.pages.length}`;
}

function monitorGraph(samples) {
  const canvas = document.createElement("canvas");
  canvas.className = "monitor-graph";
  canvas.setAttribute("aria-hidden", "true");
  canvas.width = 320;
  canvas.height = 100;
  const context = canvas.getContext("2d");
  const values = samples.slice(-30);
  context.beginPath();
  values.forEach((sample, index) => {
    const x = values.length === 1 ? 311 : 9 + index * 302 / (values.length - 1);
    const y = 92 - Math.max(0, Math.min(100, sample)) * 0.84;
    if (index) context.lineTo(x, y);
    else context.moveTo(x, y);
    if (index === values.length - 1) {
      context.fillStyle = "white";
      context.fillRect(x - 4, y - 4, 8, 8);
    }
  });
  context.lineJoin = "round";
  context.lineWidth = 5;
  context.strokeStyle = "white";
  context.stroke();
  if (values.length > 1) {
    context.lineTo(311, 100);
    context.lineTo(9, 100);
    context.fillStyle = "rgba(255,255,255,0.14)";
    context.fill();
  }
  return canvas;
}

function renderGrid() {
  const focused = document.activeElement?.closest(".keycap")?.dataset.slot;
  const focusedMixer = document.activeElement?.matches('input[type="range"]');
  deckGrid.replaceChildren();
  const page = activePage();
  if (!page) return;
  const running = runMode || page.readOnly;
  deckGrid.dataset.rows = rows;
  deckGrid.classList.toggle("running", running);
  const cells = cellsFor(page);
  for (let i = 0; i < cells.length; i++) {
    const base = page.tiles[i];
    const live = base && appState.keyStates?.[base.id];
    const tile = live ? {...base, ...(running ? live : {isActive:live.isActive})} : base;
    const keycap = document.createElement("div");
    const cell = cells[i];
    if (!cell) {
      keycap.hidden = true;
      deckGrid.append(keycap);
      continue;
    }
    keycap.style.gridColumn = (i % columns + 1) + " / span " + cell.width;
    keycap.style.gridRow = (Math.floor(i / columns) + 1) + " / span " + cell.height;
    keycap.setAttribute("role", "button");
    keycap.tabIndex = !tile && running ? -1 : 0;
    keycap.className = `keycap ${tile ? "" : "empty"}`;
    keycap.dataset.slot = i;
    keycap.setAttribute("aria-label", `Key ${i + 1}, ${tile ? tileLabel(tile) : "Empty"}${tile?.isActive ? ", active" : ""}`);
    if (!running) {
      keycap.dataset.dropSlot = i;
      if (tile) enableTileDrag(keycap, {type:"slot", pageId:page.id, slotIndex:i, sourceTileId:tile.id});
    }

    if (tile) {
      const label = running && tile.displayLabel || tileLabel(tile);
      keycap.classList.toggle("lit", !!tile.isActive);
      keycap.dataset.color = tile.keyColor || "";
      if (running && Number.isInteger(tile.progress)) {
        const bar = document.createElement("progress");
        Object.assign(bar, {max:100, value:tile.progress});
        bar.setAttribute("aria-label", "Playback progress");
        keycap.append(artwork(tile.iconData, "keycap-icon", tile.tileType.type), bar);
        keycap.setAttribute("aria-label", label + " · " + tile.detail);
      } else if (running && tile.detail) {
        const detail = document.createElement("strong");
        detail.className = "key-detail";
        detail.textContent = tile.detail;
        keycap.append(detail);
        if (Array.isArray(tile.samples) && tile.samples.length) {
          detail.classList.add("monitor-value");
          keycap.append(monitorGraph(tile.samples));
        }
        keycap.setAttribute("aria-label", `Key ${i + 1}, ${label}, ${tile.detail}`);
        if (tile.control && Number.isInteger(tile.level)) {
          const level = document.createElement("input");
          Object.assign(level, {type:"range", min:0, max:100, value:tile.level});
          level.setAttribute("aria-label", label + " volume");
          level.onpointerdown = () => { adjustingMixer = true; };
          level.onclick = event => event.stopPropagation();
          level.oninput = () => detail.textContent = level.value + "%";
          level.onchange = () => postApi("/api/set_level", {pageId:page.id, slotIndex:i, tileId:tile.id, value:Number(level.value)}).then(fetchState);
          keycap.append(level);
        }
      } else keycap.append(artwork(tile.iconData, "keycap-icon", tile.tileType.type));
      const caption = document.createElement("span");
      caption.className = "keycap-label";
      caption.textContent = running && tile.progress != null ? tile.detail : label;
      keycap.append(caption);
      keycap.title = caption.textContent;
      if (!running) {
        const actions = document.createElement("span");
        actions.className = "tile-actions";
        for (const [kind, title, icon] of [["edit", "Edit tile", uiIcon("edit")], ["remove", "Remove tile", "−"]]) {
          const button = document.createElement("button");
          button.className = `tile-action tile-${kind}`;
          button.setAttribute("aria-label", `${title} ${i + 1}`);
          button.title = title;
          button.innerHTML = icon;
          button.onpointerdown = event => event.stopPropagation();
          button.onclick = event => {
            event.stopPropagation();
            selectKey(i);
            if (kind === "edit") openModal(i, tile);
            else postApi("/api/clear_tile", keyTarget(i));
          };
          actions.append(button);
        }
        keycap.append(actions);
      }
    } else if (running) {
      keycap.setAttribute("aria-disabled", "true");
    } else {
      keycap.innerHTML = `<span class="keycap-slot-num">${i + 1}</span><span class="empty-symbol">+</span>`;
    }

    keycap.onclick = async () => {
      if (!running) return selectKey(i);
      if (tile?.tileType.action?.kind === "trackpad") return showToast("Tap this key on Android to open the trackpad.");
      if (tile && await postApi("/api/trigger_slot", {pageId:page.id, slotIndex:i, tileId:tile.id})) fetchState();
    };
    keycap.onkeydown = event => {
      if (event.target !== keycap || !["Enter", " "].includes(event.key)) return;
      event.preventDefault();
      if (event.repeat) return;
      if (running) keycap.click();
      else {
        selectKey(i);
        if (tile && event.key === "Enter") openModal(i, tile);
      }
    };
    keycap.ondblclick = () => { if (!running && tile) openModal(i, tile); };
    deckGrid.append(keycap);
  }
  if (!running) selectKey(!cells[selectedSlotIndex] ? firstEmptyKey() : selectedSlotIndex);
  if (focused !== undefined) {
    const key = deckGrid.children[focused];
    const target = focusedMixer ? key?.querySelector("input") : key;
    target?.focus({preventScroll:true});
  }
}

function renderLibrary() {
  const setup = activeTab === "setup";
  document.getElementById("setupPanel").hidden = !setup;
  drawerContent.hidden = setup;
  document.getElementById("drawerTip").hidden = setup;
  document.getElementById("addCustomTile").hidden = activeTab !== "websites";
  document.getElementById("librarySearchBar").hidden = setup;
  if (setup) return;
  drawerContent.setAttribute("aria-labelledby", `tab-${activeTab}`);
  drawerContent.replaceChildren();
  const shortcuts = [
    {name:"Desktop", macro:"WIN+D"}, {name:"Switch App", macro:"ALT+TAB"},
    {name:"Task Manager", macro:"CTRL+SHIFT+ESC"}, {name:"Copy", macro:"CTRL+C"},
    {name:"Paste", macro:"CTRL+V"}, {name:"Undo", macro:"CTRL+Z"},
    {name:"Save", macro:"CTRL+S"}, {name:"Find", macro:"CTRL+F"}
  ].map(item => ({...item, type:"shortcut"}));
  const tools = activeTab === "tools" && [
    {name:"Multi Action", preset:"multiAction"},
    ...Array.from(document.getElementById("toolKind").options, opt => ({name:opt.text, preset:opt.value}))
  ];
  const items = tools || (activeTab === "controls" ? appState.controlsLibrary : activeTab === "apps" ? appState.installedApps :
    activeTab === "websites" ? appState.websitesLibrary : shortcuts);
  const q = libraryFilter.toLowerCase().trim();
  const filtered = (items || []).filter(item => [item.name, item.action, item.macro, item.url].join(" ").toLowerCase().includes(q));
  filtered.forEach(it => {
    const el = document.createElement("button");
    el.className = "library-item";
    const tileType = {type:it.type, name:it.macro || it.name, action:it.action, url:it.url, bundleIdentifier:it.path || it.bundleIdentifier};
    enableTileDrag(el, it.preset ? {type:"preset", preset:it.preset} : {type:"library", tileType, customLabel:it.macro ? it.name : null});
    el.append(artwork(it.preset ? appState.toolIcons?.[it.preset] : it.iconData, "library-item-icon", it.type));
    const label = document.createElement("span");
    label.className = "library-item-label";
    label.textContent = it.name || it.action;
    el.append(label);
    el.title = it.macro ? `${it.name} · ${it.macro}` : it.name;
    el.onclick = () => it.preset ? configureAction(it.preset) : assignFromLibrary(tileType, it.name, it.macro ? it.name : null);
    drawerContent.append(el);
  });
  if (!filtered.length) {
    const empty = document.createElement("p");
    empty.className = "empty-library";
    empty.textContent = q ? "No matching items. Try a different search." : "No items available yet.";
    drawerContent.append(empty);
  }
  if (activeTab === "controls" && !appState.keyboardBacklight?.supported) {
    const notice = document.createElement("p");
    notice.className = "library-notice";
    notice.textContent = appState.keyboardBacklight?.message || "Checking keyboard-light support…";
    drawerContent.append(notice);
  }
}

function tileLabel(tile) {
  if (tile.tileType.type === "tool") return tile.customLabel || tile.tileType.action.kind;
  if (!tile.customLabel && tile.tileType.type === "multiAction") return "Multi Action";
  return tile.customLabel || appState.controlsLibrary?.find(it => it.action === tile.tileType?.action)?.name || tile.tileType?.name || tile.tileType?.action || "Action";
}

function artwork(data, className, type) {
  const fallback = () => {
    const span = document.createElement("span");
    span.className = className;
    span.innerHTML = uiIcon(type === "website" ? "globe" : type === "shortcut" ? "bolt" : "apps");
    return span;
  };
  if (!data) return fallback();
  const img = document.createElement("img");
  img.className = className;
  img.src = `data:image/png;base64,${data}`;
  img.alt = "";
  img.draggable = false;
  img.onerror = () => img.replaceWith(fallback());
  return img;
}

let toastTimer;
function showToast(message) {
  const toast = document.getElementById("toast");
  (document.activeElement?.closest("dialog[open]") || document.querySelector("dialog[open]") || document.body).append(toast);
  toast.textContent = message;
  toast.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { toast.hidden = true; }, 3000);
}

// Pointer dragging works in WebView2 and with touch, without native image dragging.
let tileDrag = null;

function enableTileDrag(element, payload) {
  element.draggable = false;
  element.addEventListener("dragstart", event => event.preventDefault());
  element.addEventListener("pointerdown", event => {
    if (event.button !== 0 || event.target.closest(".tile-action")) return;
    tileDrag = {payload, element, id:event.pointerId, x:event.clientX, y:event.clientY, active:false};
    element.setPointerCapture(event.pointerId);
  });
}
document.addEventListener("pointermove", event => {
  if (!tileDrag || event.pointerId !== tileDrag.id) return;
  const drag = tileDrag;
  if (!drag.active && Math.hypot(event.clientX-drag.x, event.clientY-drag.y) < 7) return;
  event.preventDefault();
  if (!drag.active) {
    drag.active = true;
    drag.ghost = drag.element.cloneNode(true);
    drag.ghost.className = "tile-drag-preview";
    drag.ghost.removeAttribute("id"); drag.ghost.querySelectorAll(".tile-actions").forEach(el=>el.remove());
    document.body.append(drag.ghost);
    document.body.classList.add("dragging-tile");
  }
  drag.ghost.style.left = `${event.clientX+14}px`; drag.ghost.style.top = `${event.clientY+14}px`;
  document.querySelectorAll(".drop-target").forEach(el=>el.classList.remove("drop-target"));
  const target = document.elementFromPoint(event.clientX,event.clientY)?.closest("[data-drop-slot]");
  target?.classList.add("drop-target");
}, {passive:false});
function finishTileDrag(event, cancelled=false) {
  if (!tileDrag || event.pointerId !== tileDrag.id) return;
  const drag = tileDrag;
  tileDrag = null;
  drag.ghost?.remove(); document.body.classList.remove("dragging-tile");
  document.querySelectorAll(".drop-target").forEach(el=>el.classList.remove("drop-target"));
  if (!drag.active) return;
  // Consume the click generated by this drag, leaving the next key press usable.
  const preventClick = e => e.stopImmediatePropagation();
  drag.element.addEventListener("click", preventClick, true);
  setTimeout(() => drag.element.removeEventListener("click", preventClick, true), 0);
  const target = !cancelled && document.elementFromPoint(event.clientX,event.clientY)?.closest("[data-drop-slot]");
  if (!target) return;
  const slotIndex = Number(target.dataset.dropSlot);
  selectedSlotIndex = slotIndex;
  if (drag.payload.type === "preset") {
    selectKey(slotIndex);
    configureAction(drag.payload.preset);
  } else if (drag.payload.type === "slot") {
    postApi("/api/swap_tiles", {pageId:drag.payload.pageId, slotA:drag.payload.slotIndex, slotB:slotIndex, sourceTileId:drag.payload.sourceTileId});
  } else {
    postApi("/api/set_tile", {...keyTarget(slotIndex), tileType:drag.payload.tileType, customLabel:drag.payload.customLabel});
  }
}
document.addEventListener("pointerup", event=>finishTileDrag(event));
document.addEventListener("pointercancel", event=>finishTileDrag(event,true));

// -----------------------------------------------------------------------------
// Modal
// -----------------------------------------------------------------------------
function availableActions(includeApps) {
  const choices = [];
  function add(group, label, action) {
    if (["sleepMac","emptyTrash","quitFrontmostApp"].includes(action.action)) return;
    if (action.type === "tool" && (["widget","trackpad"].includes(action.action.kind) ||
        action.action.kind === "volume" && action.action.option !== "mute")) return;
    choices.push({group, label, action});
  }
  if (!includeApps) {
    for (const option of ["next", "previous"]) {
      add("Switch", option === "next" ? "Next app" : "Previous app", {type:"tool", action:{kind:"switchApp", option, target:"front"}});
    }
  }
  appState.controlsLibrary.forEach(control => add("Controls", control.name, {type:control.type, action:control.action}));
  for (const page of appState.pages) {
    for (const tile of page.tiles) {
      if (!tile || ["multiAction","pageLink","discordControl"].includes(tile.tileType.type)) continue;
      if (page.readOnly && tile.tileType.type !== "obsControl") continue;
      add(page.name, tileLabel(tile), tile.tileType);
    }
  }
  if (includeApps) appState.installedApps.forEach(app => add("Apps", app.name, {type:"app", name:app.name, bundleIdentifier:app.path}));
  return choices;
}

function showBindings(tile) {
  document.getElementById("keySpan").value = tile.span || "";
  const group = document.getElementById("gestureGroup");
  const list = document.getElementById("keyGestures");
  group.open = false;
  list.replaceChildren();
  group.ontoggle = () => {
    if (group.open && !list.childElementCount) renderGestureChoices(list, tile);
  };
}

function renderGestureChoices(list, tile) {
  const choices = availableActions(false);
  const action = tile.tileType.action;
  const gestures = {hold:"Long press", double:"Double tap", left:"Swipe left", right:"Swipe right"};
  if (action?.kind !== "volume" || action.option === "mute") Object.assign(gestures, {up:"Swipe up", down:"Swipe down"});
  for (const [kind, title] of Object.entries(gestures)) {
    const row = document.createElement("label");
    row.textContent = title;
    const select = document.createElement("select");
    select.dataset.gesture = kind;
    select.add(new Option("Unassigned", ""));
    const saved = tile.bindings?.[kind];
    if (saved) {
      const option = new Option(saved.label, "saved", true, true);
      option.step = saved;
      select.add(option);
    }
    choices.forEach(({label, group, action}, i) => {
      const option = new Option(group + " · " + label, i);
      option.step = {label, action, delayMs:0};
      select.add(option);
    });
    row.append(select);
    list.append(row);
  }
}

function keyOptions() {
  const span = document.getElementById("keySpan").value || null;
  const controls = document.querySelectorAll("#keyGestures select");
  if (!controls.length) return {span};
  const bindings = {};
  for (const select of controls) {
    const step = select.selectedOptions[0]?.step;
    if (step) bindings[select.dataset.gesture] = step;
  }
  return {span, bindings: Object.keys(bindings).length ? bindings : null};
}

let editingTile = null;
let editedIcon = undefined;
function openModal(slotIndex, tile) {
  selectedSlotIndex = slotIndex;
  editingTile = keyTarget(slotIndex);
  showBindings(tile);
  document.getElementById("keyColor").value = tile.keyColor || "";
  const editAction = document.getElementById("editSteps");
  editAction.hidden = !["multiAction", "tool"].includes(tile.tileType.type);
  editAction.textContent = tile.tileType.type === "tool" ? "Edit action…" : "Edit steps…";
  editedIcon = undefined;
  document.getElementById("tileIconFile").value = "";
  document.getElementById("tileIconPreview").replaceChildren(artwork(tile?.iconData, "edit-icon-preview", tile?.tileType?.type));
  modalSlotIndex.textContent = slotIndex + 1;
  modalTileLabel.value = tile?.customLabel || "";
  modalTileInfo.textContent = tile.tileType.type === "multiAction"
    ? tile.tileType.steps.map(step => step.label).join(" → ")
    : tile.tileType.action?.kind || tile.tileType.action || tile.tileType.url || tile.tileType.name;
  btnModalSave.disabled = false;
  editModal.showModal();
}

function closeModal() {
  editModal.close();
}

// -----------------------------------------------------------------------------
// Event Listeners
// -----------------------------------------------------------------------------
function setupKeyEditor() {
  const el = id => document.getElementById(id);
  const dialog = el("keyDialog");
  const picker = el("stepPicker");
  const destination = el("linkTarget");
  const name = el("keyName");
  const switching = el("toggleSteps");
  const toolKind = el("toolKind");
  let draft, steps, first, second, choices, windows;
  function renderWindows() {
    const list = el("windowList");
    list.replaceChildren();
    for (const item of windows) {
      const row = document.createElement("div");
      row.className = "step-row";
      const text = document.createElement("span");
      text.textContent = item.app + " · " + Math.round(item.width * 100) + "% × " + Math.round(item.height * 100) + "%";
      const remove = document.createElement("button");
      Object.assign(remove, {type:"button", className:"btn-icon", textContent:"×"});
      remove.setAttribute("aria-label", "Exclude " + item.app);
      remove.onclick = () => { windows = windows.filter(window => window !== item); renderWindows(); };
      row.append(text, remove);
      list.append(row);
    }
  }
  el("captureWorkspace").onclick = async () => {
    const original = draft;
    try {
      const response = await fetch("/api/capture_workspace", {method:"POST", headers:{"Content-Type":"application/json"}, body:"{}"});
      const result = await response.json();
      if (!result.success) return showToast(result.error);
      if (original !== draft) return;
      windows = result.windows;
      renderWindows();
    } catch { showToast("Couldn’t capture open windows."); }
  };
  async function loadMixerApps(current) {
    const list = el("audioApps");
    list.replaceChildren(new Option("Main output", "system"));
    try {
      const response = await fetch("/api/mixer_apps", {method:"POST", headers:{"Content-Type":"application/json"}, body:"{}"});
      const result = await response.json();
      if (current !== draft || toolKind.value !== "volume") return;
      if (!result.success) return showToast(result.error);
      list.append(...result.apps.map(value => new Option(value, value)));
    } catch { showToast("Couldn’t list audio sessions. Enter an executable name."); }
  }
  function showTool() {
    for (const group of document.querySelectorAll("[data-tool]")) group.hidden = group.dataset.tool !== toolKind.value;
    name.placeholder = toolKind.selectedOptions[0].text;
    if (toolKind.value === "volume") loadMixerApps(draft);
  }
  toolKind.onchange = showTool;
  el("volumeTarget").onfocus = event => event.target.select();
  el("homeTarget").oninput = () => {
    const scene = el("homeTarget").value.startsWith("scene.");
    if (scene) el("homeOption").value = "turn_on";
    el("homeOption").disabled = scene;
  };
  async function configureHome(remove) {
    el("testHome").disabled = el("clearHome").disabled = true;
    el("homeStatus").textContent = "Checking…";
    const ok = await postApi("/api/home", remove ? {remove} : {address:el("homeAddress").value.trim(), token:el("homeToken").value});
    el("homeToken").value = "";
    el("testHome").disabled = el("clearHome").disabled = false;
    el("homeStatus").textContent = ok ? remove ? "Disconnected" : "Connected" : "Check the URL and access token.";
    el("clearHome").hidden = !appState.homeAddress;
  }
  el("testHome").onclick = () => configureHome(false);
  el("clearHome").onclick = () => configureHome(true);
  dialog.onclose = () => { el("homeToken").value = ""; };
  el("developerOption").onchange = () => el("programDetails").hidden = el("developerOption").value !== "run";
  async function loadTask(action, current) {
    el("developerTarget").value = el("taskDirectory").value = el("taskArguments").value = "";
    if (action.kind !== "developer") return;
    try {
      const result = await fetch("/api/local_task", {method:"POST", headers:{"Content-Type":"application/json"},
        body:JSON.stringify({action})});
      const {task} = await result.json();
      if (draft === current && task && !el("developerTarget").value) {
        el("developerTarget").value = task.path;
        el("taskArguments").value = task.arguments;
        el("taskDirectory").value = task.directory;
      }
    } catch { showToast("Local settings are unavailable."); }
  }
  el("soundOption").onchange = () => el("soundTarget").disabled = el("soundOption").value === "stop";
  function showSteps() {
    el("alternateGroup").hidden = !switching.checked;
    steps = switching.checked && el("stepSide").value === "second" ? second : first;
    renderSteps();
  }
  switching.onchange = el("stepSide").onchange = showSteps;

  for (const mode of ["editMode", "runMode"]) {
    el(mode).onclick = () => {
      runMode = mode === "runMode";
      el("keyOptions").open = false;
      refreshDeck();
    };
  }
  el("gridRows").onchange = event => {
    postApi("/api/grid_rows", {rows: Number(event.target.value)});
  };
  for (const [id, offset] of [["prevPage",-1], ["nextPage",1]]) {
    el(id).onclick = () => {
      const next = appState.pages[appState.pages.indexOf(activePage()) + offset];
      if (next) postApi("/api/select_page", {pageId:next.id});
    };
  }
  document.addEventListener("click", event => {
    for (const menu of document.querySelectorAll(".page-options[open]")) {
      if (!menu.contains(event.target) || event.target.closest("button")) menu.open = false;
    }
  });
  document.addEventListener("keydown", event => {
    if (event.key === "Escape") document.querySelectorAll(".page-options[open]").forEach(menu => menu.open = false);
  });
  el("exportProfile").onclick = async () => {
    if (!confirm("Export all saved pages? This includes snippets, artwork and local paths. Keep the backup private.")) return;
    try {
      const result = await fetch("/api/export_profile", {method:"POST", headers:{"Content-Type":"application/json"}, body:"{}"});
      const {profile, success, error} = await result.json();
      if (!success) return showToast(error);
      if (!profile) return;
      const file = document.createElement("a");
      file.href = URL.createObjectURL(new Blob([JSON.stringify(profile)], {type:"application/json"}));
      file.download = "WinDeck Profile.json";
      file.click();
      setTimeout(() => URL.revokeObjectURL(file.href), 10000);
    } catch { showToast("Could not export the profile."); }
  };
  el("importProfile").onclick = () => el("profileFile").click();
  el("profileFile").onchange = async event => {
    const file = event.target.files[0];
    event.target.value = "";
    if (!file || file.size > 64 * 1024 * 1024) return showToast("Choose a WinDeck profile up to 64 MB.");
    try {
      const profile = JSON.parse(await file.text());
      if (!Array.isArray(profile.pages)) throw new Error();
      if (!confirm("Add " + profile.pages.length + " pages? Keys can open apps and run actions. Only import trusted profiles.")) return;
      if (await postApi("/api/import_profile", profile)) showToast("Pages imported. A backup was saved.");
    } catch { showToast("Invalid profile."); }
  };
  el("duplicatePage").onclick = () => postApi("/api/duplicate_page", {pageId:activePage().id});
  el("editKey").onclick = () => openModal(selectedSlotIndex, activePage().tiles[selectedSlotIndex]);
  el("copyKey").onclick = () => {
    const target = keyTarget();
    copiedKey = {sourcePageId:target.pageId, sourceSlotIndex:target.slotIndex, sourceTileId:target.expectedTileId};
    selectKey(selectedSlotIndex);
    showToast("Key copied");
  };
  el("pasteKey").onclick = () => postApi("/api/copy_tile", {...keyTarget(), ...copiedKey});

  function renderSteps() {
    const list = el("stepList");
    list.replaceChildren();
    steps.forEach((step, i) => {
      const row = document.createElement("div");
      row.className = "step-row";
      const title = document.createElement("span");
      title.textContent = `${i + 1}. ${step.label}`;
      title.title = step.label;
      const delay = document.createElement("input");
      Object.assign(delay, {type:"number", min:"0", max:"60000", step:"1", required:true, value:step.delayMs});
      delay.setAttribute("aria-label", `Delay before step ${i + 1} in milliseconds`);
      delay.oninput = () => step.delayMs = delay.value;
      row.append(title, delay, "ms");
      for (const [label, symbol, offset] of [["Move up","↑",-1], ["Move down","↓",1], ["Remove","×",0]]) {
        const button = document.createElement("button");
        button.className = "btn-icon";
        button.type = "button";
        button.textContent = symbol;
        button.setAttribute("aria-label", `${label} step ${i + 1}`);
        button.disabled = i + offset < 0 || i + offset >= steps.length;
        button.onclick = () => {
          const [removed] = steps.splice(i, 1);
          if (offset) steps.splice(i + offset, 0, removed);
          renderSteps();
        };
        row.append(button);
      }
      list.append(row);
    });
    el("stepSide").options[0].text = "First · " + first.length;
    el("stepSide").options[1].text = "Second · " + second.length;
    el("saveKey").disabled = switching.checked ? !first.length || !second.length : first.length < 2;
    el("addStep").disabled = steps.length >= 16 || !choices.length;
  }

  function openKeyDialog(kind, preset) {
    const key = activePage().tiles[selectedSlotIndex];
    const edit = ["multiAction", "tool"].includes(kind) && key?.tileType.type === kind &&
      (!preset || kind === "multiAction" || preset === key.tileType.action.kind);
    draft = {...keyTarget(), kind, edit};
    el("keyTitle").textContent = {tool:"Configure action", multiAction:"Multi Action", createFolder:"Create folder", pageLink:"Link to page"}[kind];
    el("saveKey").disabled = false;
    el("keyNameGroup").hidden = kind === "pageLink";
    name.required = kind === "createFolder";
    name.value = edit ? key.customLabel || "" : "";
    name.placeholder = kind === "createFolder" ? "Folder name" : "Multi Action";
    el("linkGroup").hidden = kind !== "pageLink";
    el("stepsGroup").hidden = kind !== "multiAction";
    el("toolGroup").hidden = kind !== "tool";
    if (kind === "tool") {
      const saved = edit ? key.tileType.action : {};
      windows = saved.windows || [];
      renderWindows();
      toolKind.disabled = edit;
      toolKind.value = saved.kind || preset || "text";
      for (const item of toolKind.options) {
        const field = el(item.value + "Target");
        const style = el(item.value + "Option");
        if (style) style.value = saved.kind === item.value ? saved.option : style.options[0].value;
        if (field) field.value = saved.kind === item.value && saved.option !== "stop" ? saved.target :
          item.value === "volume" ? "system" : field.options?.[0].value || "";
      }
      el("soundOption").onchange();
      el("developerOption").onchange();
      el("homeAddress").value = appState.homeAddress || "";
      el("homeStatus").textContent = appState.homeAddress ? "Connection saved" : "";
      el("clearHome").hidden = !appState.homeAddress;
      el("homeTarget").oninput();
      loadTask(saved, draft);
      showTool();
    }
    el("stepList").replaceChildren();
    if (kind === "pageLink") {
      destination.replaceChildren();
      appState.pages.filter(p => !p.readOnly && p.id !== draft.pageId).forEach(p => destination.add(new Option(p.name, p.id)));
    }
    if (kind === "multiAction") {
      const alternate = edit && key.tileType.alternate;
      switching.checked = !!alternate;
      first = edit ? key.tileType.steps.map(step => ({...step})) : [];
      second = alternate ? alternate.steps.map(step => ({...step})) : [];
      el("stepSide").value = "first";
      el("secondName").value = alternate?.label || "Off";
      choices = availableActions(true);
      picker.replaceChildren(...choices.map(({group, label}, i) => new Option(group + " · " + label, i)));
      showSteps();
    }
    dialog.showModal();
  }

  for (const kind of ["createFolder","pageLink","multiAction","tool"]) el(kind).onclick = () => openKeyDialog(kind);
  el("editSteps").onclick = () => {
    if (btnModalSave.disabled) return;
    openKeyDialog(activePage().tiles[selectedSlotIndex].tileType.type);
    draft.keyColor = el("keyColor").value || null;
    draft.customIcon = editedIcon;
    Object.assign(draft, keyOptions());
    name.value = modalTileLabel.value;
  };
  el("addStep").onclick = () => {
    const {label, action} = choices[picker.value];
    steps.push({label, action, delayMs:0});
    renderSteps();
  };
  el("cancelKey").onclick = () => dialog.close();
  el("keyForm").onsubmit = async event => {
    event.preventDefault();
    const {kind, edit, ...target} = draft;
    const label = name.value.trim();
    let ok;
    if (kind === "createFolder") {
      ok = await postApi("/api/create_folder", {...target, name:label});
    } else if (kind === "pageLink") {
      ok = await postApi("/api/set_tile", {...target, tileType:{type:kind, pageID:destination.value}});
    } else if (kind === "tool") {
      const id = toolKind.value;
      const option = el(id + "Option")?.value || (id === "workspace" ? "restore" : id === "trackpad" ? "trackpad" : "readout");
      const raw = el(id + "Target")?.value ?? (["window","switchApp"].includes(id) ? "front" : id === "spotify" ? "spotify" : id === "trackpad" ? "pointer" : "saved");
      const value = id === "text" ? raw : option === "stop" ? "all" : raw.trim();
      const action = {kind:id, target:value, option};
      if (id === "workspace") {
        if (!windows.length) return showToast("Capture open windows first.");
        action.windows = windows;
      }
      const shortName = id === "switchApp" ? el("switchAppOption").selectedOptions[0].text : id === "home" ? value.split(".").pop().replaceAll("_", " ") : id === "spotify" ? el("spotifyOption").selectedOptions[0].text : id === "window" ? option : id === "widget" ? value : id === "sound" ? (option === "stop" ? "Stop sounds" : value.split(/[\\/]/).pop().replace(/\.\w+$/, "")) :
        id === "volume" ? (value === "system" ? "Volume" : value.replace(/\.exe$/i, "")) : name.placeholder;
      const body = {...target, customLabel:label || shortName};
      if (id === "developer") {
        body.localTask = {mode:option, path:value, directory:el("taskDirectory").value.trim(), arguments:el("taskArguments").value};
      }
      ok = edit ? await postApi("/api/edit_tile", {...body, tool:action}) :
        await postApi("/api/set_tile", {...body, tileType:{type:kind, action}});
    } else {
      const actions = list => list.map(step => ({...step, delayMs:Number(step.delayMs)}));
      const body = {...target, customLabel:label || null};
      const payload = {steps:actions(first), alternate:switching.checked ?
        {label:el("secondName").value.trim() || "Off", steps:actions(second)} : null};
      ok = edit ? await postApi("/api/edit_tile", {...body, ...payload}) :
        await postApi("/api/set_tile", {...body, tileType:{type:kind, ...payload}});
    }
    if (ok) {
      dialog.close();
      if (editModal.open) closeModal();
      if (!edit && activePage().id === target.pageId) selectKey(firstEmptyKey());
    }
  };
  return preset => {
    if (selectedSlotIndex < 0) return showToast("Drag the action to a key or select a key to replace.");
    openKeyDialog(preset === "multiAction" ? "multiAction" : "tool", preset);
  };
}

function setupEventListeners() {
  document.getElementById("disconnectDevice").onclick = () => postApi("/api/disconnect_device", {clientId: appState.connectedClientID});
  document.getElementById("chkLogin").onchange = e => postApi("/api/launch_at_login", {enabled: e.target.checked});
  document.getElementById("btnTriggers").onclick = () => {
    const page = appState.pages.find(p => p.id === appState.selectedPageId);
    if (!page || page.readOnly) return;
    const apps = prompt("Switch to this page when an app comes to the foreground. Enter executable names separated by commas.", page.triggerApps.join(", "));
    if (apps !== null) postApi("/api/page_triggers", {pageId: page.id, apps});
  };
  document.getElementById("btnSync").onclick = async () => {
    if (await postApi("/api/sync")) showToast("Page sent to phone");
  };
  const websiteDialog = document.getElementById("websiteDialog");
  document.getElementById("addCustomTile").onclick = () => selectedSlotIndex < 0
    ? showToast("Select a key to replace first.") : websiteDialog.showModal();
  document.getElementById("cancelWebsite").onclick = () => websiteDialog.close();
  document.getElementById("websiteForm").onsubmit = async event => {
    event.preventDefault();
    const name = document.getElementById("websiteName").value.trim();
    const url = document.getElementById("websiteUrl").value.trim();
    if (await assignFromLibrary({type:"website", name, url}, name)) {
      websiteDialog.close();
    }
  };
  const shortcutInput = document.getElementById("shortcutInput");
  const assign = document.getElementById("assignShortcut");
  const modifiers = document.querySelectorAll("[data-modifier]");
  const updateShortcut = () => { assign.disabled = !shortcutInput.value.trim(); };
  modifiers.forEach(button => { button.onclick = () => {
    button.setAttribute("aria-pressed", button.getAttribute("aria-pressed") !== "true");
    const keys = Array.from(modifiers).filter(b => b.getAttribute("aria-pressed") === "true").map(b => b.dataset.modifier);
    const key = shortcutInput.value.split("+").filter(part => !["WIN","ALT","CTRL","SHIFT"].includes(part)).pop();
    shortcutInput.value = [...keys, ...(key ? [key] : [])].join("+");
    updateShortcut();
  }; });
  shortcutInput.onkeydown = event => {
    if (event.key === "Tab") return;
    if (["Backspace", "Delete"].includes(event.key) && !event.ctrlKey && !event.altKey) {
      shortcutInput.value = ""; modifiers.forEach(b => b.setAttribute("aria-pressed", "false")); updateShortcut(); event.preventDefault(); return;
    }
    if (["Control", "Shift", "Alt", "Meta"].includes(event.key)) return;
    event.preventDefault();
    const keys = [];
    for (const [pressed, name] of [[event.metaKey,"WIN"],[event.altKey,"ALT"],[event.ctrlKey,"CTRL"],[event.shiftKey,"SHIFT"]]) {
      if (pressed || document.querySelector(`[data-modifier="${name}"]`).getAttribute("aria-pressed") === "true") keys.push(name);
    }
    const key = ({" ":"SPACE", Escape:"ESC", ArrowLeft:"LEFT", ArrowRight:"RIGHT", ArrowUp:"UP", ArrowDown:"DOWN"})[event.key] || event.key.toUpperCase();
    shortcutInput.value = [...keys, key].join("+");
    modifiers.forEach(button => button.setAttribute("aria-pressed", keys.includes(button.dataset.modifier)));
    updateShortcut();
  };
  shortcutInput.oninput = updateShortcut;
  document.getElementById("shortcutForm").onsubmit = async event => {
    event.preventDefault();
    const name = shortcutInput.value.trim();
    if (name) await assignFromLibrary({type:"shortcut", name}, name);
  };
  document.getElementById("checkUpdates").onclick = async () => {
    if (await postApi("/api/check_updates")) showToast("Checking for updates…");
  };
  document.getElementById("supportMacDeck").onclick = () => postApi("/api/support", {});
  const settings = document.getElementById("integrationSettings");
  const port = document.getElementById("obsPort");
  const password = document.getElementById("obsPassword");
  const clear = document.getElementById("clearPassword");
  document.getElementById("openIntegrations").onclick = () => {
    port.value = appState.obsPort;
    password.value = "";
    clear.checked = false;
    settings.showModal();
  };
  document.getElementById("closeIntegrations").onclick = () => settings.close();
  document.getElementById("integrationForm").onsubmit = async (event) => {
    event.preventDefault();
    if (await postApi("/api/obs_settings", {port: Number(port.value), password: clear.checked ? "" : password.value, clearPassword: clear.checked})) {
      password.value = "";
      settings.close();
    }
  };
  for (const name of ["OBS", "Discord"]) {
    document.getElementById("chk" + name).onchange = event =>
      postApi("/api/set_toggles", {["show" + name]: event.target.checked});
  }
  btnAddPage.addEventListener("click", () => {
    const name = prompt("Enter page name:", `Page ${appState.pages.filter(p => !p.readOnly).length + 1}`);
    if (name) postApi("/api/add_page", { name });
  });

  btnRenamePage.addEventListener("click", () => {
    const activePage = appState.pages.find((p) => p.id === appState.selectedPageId);
    if (!activePage) return;
    const name = prompt("Rename page:", activePage.name);
    if (name) postApi("/api/rename_page", { pageId: activePage.id, name });
  });

  btnDeletePage.addEventListener("click", () => {
    const activePage = appState.pages.find((p) => p.id === appState.selectedPageId);
    if (!activePage || appState.pages.filter(p => !p.readOnly).length <= 1) {
      alert("Cannot delete the only remaining page.");
      return;
    }
    if (confirm(`Delete page "${activePage.name}"?`)) {
      postApi("/api/delete_page", { pageId: activePage.id });
    }
  });

  btnToggleLibrary.addEventListener("click", () => {
    libraryHidden = !libraryHidden;
    renderPages();
  });


  chkRunningApps.addEventListener("change", (e) => {
    postApi("/api/set_toggles", { showRunningApps: e.target.checked });
  });

  chkBrowserControl.addEventListener("change", (e) => {
    postApi("/api/set_toggles", { showBrowserControl: e.target.checked });
  });

  configureAction = setupKeyEditor();
  document.getElementById("openDevices").onclick = async () => {
    const hint = document.getElementById("desktopAddresses");
    hint.hidden = true;
    devicesDialog.showModal();
    try {
      const addresses = await (await fetch("/api/addresses")).json();
      if (addresses.length) {
        hint.textContent = "Can’t find this PC? Tap Connect by IP on the phone and enter " + addresses.join(" or ") + ".";
        hint.hidden = false;
      }
    } catch { /* Discovery and pairing work without an address hint. */ }
  };
  document.getElementById("cancelPairing").onclick = () => postApi("/api/cancel_pairing");

  tabButtons.forEach((btn) => {
    btn.addEventListener("click", () => {
      tabButtons.forEach((b) => { b.classList.remove("active"); b.setAttribute("aria-selected", "false"); });
      btn.classList.add("active");
      btn.setAttribute("aria-selected", "true");
      if (activeTab !== btn.dataset.tab) libraryFilter = librarySearch.value = "";
      activeTab = btn.dataset.tab;
      renderLibrary();
    });
  });

  tabButtons.forEach((button, index) => button.addEventListener("keydown", event => {
    if (!["ArrowLeft", "ArrowRight", "Home", "End"].includes(event.key)) return;
    event.preventDefault();
    const target = event.key === "Home" ? 0 : event.key === "End" ? tabButtons.length - 1 :
      (index + (event.key === "ArrowRight" ? 1 : -1) + tabButtons.length) % tabButtons.length;
    tabButtons[target].focus(); tabButtons[target].click();
  }));
  librarySearch.addEventListener("input", (e) => {
    libraryFilter = e.target.value;
    renderLibrary();
  });

  editModal.addEventListener("close", () => { editingTile = null; });
  btnCloseModal.addEventListener("click", closeModal);

  document.getElementById("tileIconFile").onchange = async event => {
    const input = event.target;
    const file = input.files[0];
    const tile = editingTile;
    const stillSelected = () => editModal.open && editingTile === tile && input.files[0] === file;
    btnModalSave.disabled = false;
    if (!file) return;
    if (file.size > 5 * 1024 * 1024) { showToast("Choose an image smaller than 5 MB."); return; }
    btnModalSave.disabled = true;
    try {
      const data = await new Promise((resolve, reject) => {
        const reader = new FileReader(); reader.onload = () => resolve(reader.result.split(",")[1]); reader.onerror = reject; reader.readAsDataURL(file);
      });
      if (!stillSelected()) return;
      editedIcon = data;
      const img = document.createElement("img"); img.className = "edit-icon-preview";
      img.src = `data:${file.type};base64,${data}`; img.alt = "Selected tile icon";
      document.getElementById("tileIconPreview").replaceChildren(img);
    } catch {
      if (stillSelected()) showToast("This image could not be opened.");
    } finally {
      if (stillSelected()) btnModalSave.disabled = false;
    }
  };
  document.getElementById("resetTileIcon").onclick = () => {
    document.getElementById("tileIconFile").value = "";
    btnModalSave.disabled = false;
    editedIcon = null;
    document.getElementById("tileIconPreview").textContent = "Default icon will be restored";
  };
  btnModalSave.addEventListener("click", async () => {
    if (!editingTile) return;
    const body = {...editingTile, ...keyOptions(), keyColor:document.getElementById("keyColor").value || null, customLabel:modalTileLabel.value.trim() || null};
    if (editedIcon !== undefined) body.customIcon = editedIcon;
    const tile = editingTile;
    if (await postApi("/api/edit_tile", body) && editingTile === tile && editModal.open) closeModal();
  });

  btnModalClearSlot.addEventListener("click", async () => {
    const tile = editingTile;
    if (tile && await postApi("/api/clear_tile", tile) && editingTile === tile) closeModal();
  });
}

function escapeHtml(str) {
  if (!str) return "";
  return String(str)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

document.addEventListener("DOMContentLoaded", init);

function uiIcon(name) {
  const paths = {
    grid:'<rect x="3" y="3" width="7" height="7" rx="1.5"/><rect x="14" y="3" width="7" height="7" rx="1.5"/><rect x="3" y="14" width="7" height="7" rx="1.5"/><rect x="14" y="14" width="7" height="7" rx="1.5"/>',
    apps:'<rect x="3" y="4" width="15" height="13" rx="2"/><path d="M7 17v3h14V8h-3"/>',
    phone:'<rect x="6" y="2" width="12" height="20" rx="3"/><path d="M10 5h4M11 19h2"/>',
    sync:'<path d="M20 8a8 8 0 0 0-14-3L3 8m0-5v5h5m-4 8a8 8 0 0 0 14 3l3-3m0 5v-5h-5"/>',
    globe:'<circle cx="12" cy="12" r="9"/><ellipse cx="12" cy="12" rx="4" ry="9"/><path d="M3 12h18M5 7h14M5 17h14"/>',
    controls:'<path d="m5 15 7-7 7 7"/>',
    bolt:'<path d="m13 2-9 12h7l-1 8 10-13h-8z"/>',
    edit:'<path d="m15 4 5 5M4 15 16 3a2 2 0 0 1 3 0l2 2a2 2 0 0 1 0 3L9 20l-6 1z"/>',
    power:'<path d="M12 2v10M6 5a9 9 0 1 0 12 0"/>',
    record:'<circle cx="12" cy="12" r="9"/><circle cx="12" cy="12" r="4" fill="currentColor" stroke="none"/>',
    chat:'<path d="M4 3h11a2 2 0 0 1 2 2v9H8l-5 4V5a2 2 0 0 1 1-2Z"/><path d="M17 7h3a2 2 0 0 1 2 2v12l-5-4h-6v-3"/>',
    settings:'<path d="m9 3 1-2h4l1 2 3 2 3 1v4l-2 2v3l1 3-3 3-3-1h-3l-2 2H5l-1-3-2-3-2-1v-4l2-2V6l3-3 3 1z" transform="translate(2 2) scale(.82)"/><circle cx="12" cy="12" r="3"/>',
    heart:'<path d="M20 5a5 5 0 0 0-8 1 5 5 0 0 0-8-1c-5 5 3 12 8 16 5-4 13-11 8-16Z"/>',
    keyboard:'<rect x="2" y="7" width="20" height="13" rx="2"/><path d="M5 11h1m3 0h1m3 0h1m3 0h1M5 15h1m3 0h1m3 0h1m3 0h1M8 18h8M12 1v3M5 2l2 3m12-3-2 3"/>',
    broadcast:'<circle cx="12" cy="10" r="2" fill="currentColor"/><path d="M12 12v10M7 5a7 7 0 0 0 0 10m10-10a7 7 0 0 1 0 10M4 2a11 11 0 0 0 0 16M20 2a11 11 0 0 1 0 16"/>'
  };
  return `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${paths[name] || paths.grid}</svg>`;
}
