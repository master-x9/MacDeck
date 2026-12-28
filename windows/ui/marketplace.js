function setupMarketplace() {
  const el = id => document.getElementById(id);
  const dialog = el("market");
  const message = el("marketError");
  const list = el("marketList");
  let packs = [], selected;

  function show(pack) {
    selected = pack;
    message.textContent = "";
    el("marketTitle").textContent = selected?.name || "Marketplace";
    el("marketIntro").textContent = selected?.description || "Install a local pack as a new page. Each key is editable.";
    el("marketBack").hidden = el("installPack").hidden = !selected;
    list.replaceChildren();
    for (const item of selected?.keys || packs) {
      const row = document.createElement(selected ? "div" : "button");
      row.className = "pack-row";
      const label = document.createElement("strong");
      label.textContent = selected ? item.title : item.name + " · " + item.keys.length + " keys";
      const caption = document.createElement("span");
      caption.textContent = selected ? item.kind + " · " + item.value : item.description;
      if (!selected) row.onclick = () => show(item);
      row.append(label, caption);
      list.append(row);
    }
    list.scrollTop = 0;
  }

  async function request(endpoint, body) {
    const response = await fetch(endpoint, {method:"POST", headers:{"Content-Type":"application/json"},
      body:JSON.stringify(body)});
    if (!response.ok) throw new Error("Couldn’t load the plugin.");
    const data = await response.json();
    if (!data.success) throw new Error(data.error);
    return data;
  }

  el("openMarket").onclick = async () => {
    dialog.showModal();
    show();
    try {
      packs = (await request("/api/marketplace", {})).packs;
      if (!selected) show();
    } catch (error) { message.textContent = error.message; }
  };
  el("marketBack").onclick = () => show();
  el("closeMarket").onclick = () => dialog.close();
  el("choosePack").onclick = () => el("packFile").click();
  el("packFile").onchange = async event => {
    const file = event.target.files[0];
    event.target.value = "";
    if (!file) return;
    if (file.size > 65536) { message.textContent = "Choose a MacDeck plugin up to 64 KB."; return; }
    try {
      const pack = JSON.parse(await file.text());
      await request("/api/preview_plugin", pack);
      show(pack);
    } catch { message.textContent = "Check the plugin format and actions."; }
  };
  el("installPack").onclick = async () => {
    el("installPack").disabled = true;
    if (await postApi("/api/install_plugin", selected)) dialog.close();
    else message.textContent = "Couldn’t install the pack. Check the page count.";
    el("installPack").disabled = false;
  };
}
