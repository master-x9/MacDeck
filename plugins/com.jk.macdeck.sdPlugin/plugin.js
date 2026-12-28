"use strict";

const net = require("node:net");
const os = require("node:os");
const path = require("node:path");

const arg = name => process.argv[process.argv.indexOf("-" + name) + 1];
const socketPath = path.join(os.homedir(), "Library/Caches/com.jk.MacDeck/editor/keys.sock");
const deck = new WebSocket("ws://127.0.0.1:" + Number(arg("port")));
const visible = new Map();
let mac;
let catalog;
let inspector;
let retry;
let pending;

function send(event, context, payload) {
    if (deck.readyState === WebSocket.OPEN) deck.send(JSON.stringify({ event, context, payload }));
}

// Only placements cross back to MacDeck. Key presses must come from a paired phone.
function publish() {
    if (!mac?.writable || mac.connecting) return;
    const keys = [...visible.values()].filter(item => item.keyID)
        .map(({ device, row, column, keyID }) => ({ device, row, column, keyID }));
    mac.write(JSON.stringify(keys) + "\n");
}

// Moving one key fires disappear and appear. Send the completed layout once.
function schedulePublish() {
    clearTimeout(pending);
    pending = setTimeout(publish, 70);
}

function title(context) {
    const item = visible.get(context);
    if (!item) return;
    const key = catalog?.find(key => key.id === item.keyID);
    const title = !item.keyID ? "Choose key" : !catalog ? "Offline" : key?.label || "Reassign";
    send("setTitle", context, { title: Array.from(title).slice(0, 12).join(""), target: 0 });
    if (item.image !== key?.image) {
        item.image = key?.image;
        send("setImage", context, { image: item.image ? "data:image/png;base64," + item.image : "", target: 0 });
    }
}

function showChoices() {
    if (inspector) send("sendToPropertyInspector", inspector, {
        keys: catalog?.map(({ id, label, page, slot }) => ({ id, label, page, slot })) ?? null
    });
}

function refresh() {
    for (const context of visible.keys()) title(context);
    showChoices();
}

function connect() {
    let buffer = "";
    mac = net.createConnection(socketPath);
    mac.setEncoding("utf8");
    mac.on("connect", publish);
    mac.on("data", data => {
        buffer += data;
        if (buffer.length > 4 * 1024 * 1024) return mac.destroy();
        let split;
        while ((split = buffer.indexOf("\n")) !== -1) {
            let message;
            try { message = JSON.parse(buffer.slice(0, split)); } catch { return mac.destroy(); }
            buffer = buffer.slice(split + 1);
            if (!Array.isArray(message) || !message.every(k => typeof k?.id === "string" &&
                typeof k.label === "string" && typeof k.page === "string" && Number.isInteger(k.slot) &&
                (k.image === undefined || typeof k.image === "string"))) {
                return mac.destroy();
            }
            catalog = message;
            refresh();
        }
    });
    mac.on("error", () => mac.destroy());
    mac.on("close", () => {
        if (catalog) {
            catalog = undefined;
            refresh();
        }
        if (deck.readyState === WebSocket.OPEN) retry = setTimeout(connect, 2500);
    });
}

deck.onopen = () => {
    deck.send(JSON.stringify({ event: arg("registerEvent"), uuid: arg("pluginUUID") }));
    connect();
};
deck.onmessage = ({ data }) => {
    const { event, action, device, context, payload } = JSON.parse(data);
    if (action !== "com.jk.macdeck.phone") return;
    switch (event) {
        case "willAppear":
        case "didReceiveSettings": {
            const previous = visible.get(context);
            const { column, row } = payload.coordinates || previous || {};
            if (payload.isInMultiAction || !Number.isInteger(column) || !Number.isInteger(row) || !(device || previous?.device)) return;
            const id = payload.settings?.keyID;
            const keyID = typeof id === "string" && /^[a-f\d]{8}(-[a-f\d]{4}){3}-[a-f\d]{12}$/i.test(id) ? id.toUpperCase() : null;
            visible.set(context, { device: device || previous.device, row, column, keyID, image: previous?.image });
            title(context);
            schedulePublish();
            break;
        }
        case "willDisappear":
            visible.delete(context);
            if (inspector === context) inspector = undefined;
            schedulePublish();
            break;
        case "propertyInspectorDidAppear":
        case "sendToPlugin":
            inspector = context;
            showChoices();
            break;
        case "propertyInspectorDidDisappear":
            if (inspector === context) inspector = undefined;
            break;
    }
};
deck.onclose = () => {
    clearTimeout(pending);
    clearTimeout(retry);
    mac?.destroy();
};
