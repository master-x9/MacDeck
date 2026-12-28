"use strict";

window.connectElgatoStreamDeckSocket = (port, uuid, event, info, actionInfo) => {
    const socket = new WebSocket("ws://127.0.0.1:" + Number(port));
    const select = document.getElementById("key");
    const status = document.getElementById("status");
    const { action, payload } = JSON.parse(actionInfo);
    let selected = payload.settings?.keyID || "";
    let keys;

    function render() {
        select.disabled = !keys?.length;
        select.replaceChildren(new Option(keys ? "Choose a saved key" : "MacDeck offline", ""));
        if (!keys) {
            status.textContent = "Open MacDeck and turn on Stream Deck in Settings.";
            return;
        }
        let group;
        for (const item of keys) {
            if (group?.label !== item.page) {
                group = document.createElement("optgroup");
                group.label = item.page;
                select.append(group);
            }
            group.append(new Option((item.slot + 1) + "  ·  " + item.label, item.id));
        }
        select.value = selected;
        if (!keys.length) status.textContent = "Add a key to a saved page in MacDeck first.";
        else if (selected && !select.value) {
            select.value = "";
            status.textContent = "That key was removed. Choose another saved key.";
        } else status.textContent = selected
            ? "On your phone, tap the page name or dots and choose Stream Deck."
            : "Choose a key to put it on your phone’s Stream Deck page.";
    }

    socket.onopen = () => {
        socket.send(JSON.stringify({ event, uuid }));
        socket.send(JSON.stringify({ event: "sendToPlugin", action, context: uuid, payload: { request: "keys" } }));
    };
    socket.onmessage = ({ data }) => {
        const message = JSON.parse(data);
        if (message.event === "sendToPropertyInspector") keys = message.payload.keys;
        else if (message.event === "didReceiveSettings") selected = message.payload.settings?.keyID || "";
        else return;
        render();
    };
    select.onchange = () => {
        selected = select.value;
        socket.send(JSON.stringify({ event: "setSettings", context: uuid, payload: { keyID: selected } }));
        render();
    };
};
