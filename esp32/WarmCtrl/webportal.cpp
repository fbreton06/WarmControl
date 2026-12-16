#include <ArduinoJson.h>
#include <WebServer.h>
#include <Update.h>
#include <WiFi.h>
#include <esp_task_wdt.h>
#include "globals.h"

// -------------------------------------------------------
//  CSS + JS partagés
// -------------------------------------------------------
#define STYLE_HTML R"rawliteral(
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<style>
    *{box-sizing:border-box;margin:0;padding:0}
    body{font-family:sans-serif;background:#1a1a2e;color:#e0e0e0;min-height:100vh;display:flex;align-items:center;justify-content:center;padding:16px}
    .card{background:#16213e;border-radius:12px;padding:28px 32px;width:100%;max-width:480px;box-shadow:0 4px 24px #0004}
    h1{font-size:1.3rem;font-weight:600;margin-bottom:4px;color:#fff}
    .sub{font-size:.85rem;color:#7b8fa1;margin-bottom:24px}
    .badge{display:inline-block;font-size:.75rem;padding:2px 10px;border-radius:20px;margin-bottom:20px}
    .badge.ap{background:#3d1a00;color:#ff7043}
    .badge.sta{background:#0a2e1a;color:#4caf50}
    label{display:block;font-size:.82rem;color:#9aa5b4;margin-bottom:4px;margin-top:14px}
    input[type=text],input[type=password],input[type=number]{width:100%;padding:9px 12px;border-radius:8px;border:1px solid #2a3a50;background:#0f3460;color:#e0e0e0;font-size:.95rem}
    input[type=text]:focus,input[type=password]:focus,input[type=number]:focus{outline:none;border-color:#4a90e2}
    .btn{display:block;width:100%;padding:11px;margin-top:20px;border-radius:8px;border:none;font-size:1rem;font-weight:600;cursor:pointer;transition:opacity .2s}
    .btn:hover{opacity:.85}
    .btn-primary{background:#1565c0;color:#fff}
    .btn-danger{background:#b71c1c;color:#fff}
    .btn-success{background:#1b5e20;color:#fff}
    .section{margin-top:24px;padding-top:20px;border-top:1px solid #1e3050}
    .row{display:flex;gap:12px}
    .row>*{flex:1}
    #progress-bar{height:6px;border-radius:3px;background:#1565c0;width:0%;transition:width .3s;margin-top:10px}
    .version{font-size:.78rem;color:#7b8fa1;margin-top:6px}
    a{color:#4a90e2;text-decoration:none}
    /* Password with eye */
    .pw-wrap{position:relative;margin-top:0}
    .pw-wrap input{padding-right:42px}
    .pw-eye{position:absolute;right:0;top:0;height:100%;width:40px;background:none;border:none;cursor:pointer;color:#7b8fa1;display:flex;align-items:center;justify-content:center;font-size:1.1rem;transition:color .2s}
    .pw-eye:hover{color:#e0e0e0}
    /* Statut */
    .grid{display:grid;grid-template-columns:1fr 1fr;gap:8px 16px;font-size:.88rem}
    .grid span{color:#7b8fa1}
    .grid b{color:#fff;font-weight:600}
    .row .btn{margin-top:12px}
    .btn-off{background:#37474f;color:#fff}
    .btn-eco{background:#00695c;color:#fff}
</style>
<script>
function togglePw(eyeBtn) {
    var wrap = eyeBtn.closest('.pw-wrap');
    var inp  = wrap.querySelector('input');
    var show = inp.type === 'password';
    inp.type = show ? 'text' : 'password';
    eyeBtn.textContent = show ? '🙈' : '👁️';
    eyeBtn.title = show ? 'Masquer' : 'Afficher';
}
</script>
)rawliteral"

// -------------------------------------------------------
//  Portail (WiFi connecté) : statut, commandes, paramètres, mise à jour.
//  Plus de page AP : sans WiFi, la configuration se fait en Bluetooth.
// -------------------------------------------------------
static const char PAGE_PORTAL[] PROGMEM = R"rawliteral(
<!DOCTYPE html>
<html>
<head>
)rawliteral" STYLE_HTML R"rawliteral(
    <title>%HOSTNAME%</title>
</head>
<body>
    <div class="card">
        <h1>🌡️ <span id="title">%HOSTNAME%</span></h1>
        <p class="sub">Portail de configuration</p>
        <span class="badge sta">WiFi connecté — <span id="ip">…</span></span>
        <p class="version">Firmware : <strong id="version">…</strong></p>

        <!-- Statut -->
        <div class="section">
            <h2 style="font-size:1rem;color:#90caf9;margin-bottom:12px">📊 Statut</h2>
            <div class="grid">
                <span>Radiateur</span><b id="st-power">…</b>
                <span>Mesure</span><b id="st-measure">…</b>
                <span>Consigne active</span><b id="st-order">…</b>
                <span>Chauffe</span><b id="st-heat">…</b>
                <span>Mode</span><b id="st-eco">…</b>
                <span>Broker MQTT</span><b id="st-mqtt">…</b>
            </div>
        </div>

        <!-- Commandes -->
        <div class="section">
            <h2 style="font-size:1rem;color:#90caf9;margin-bottom:4px">🎛️ Commandes</h2>
            <div class="row">
                <button class="btn btn-off" id="btn-power" onclick="togglePower()">⏻ Éteindre</button>
                <button class="btn btn-eco" id="btn-eco" onclick="toggleEco()">🌿 Mode éco</button>
            </div>
            <div class="row">
                <div>
                    <label>Consigne normale (°C)</label>
                    <input type="number" id="order" min="5" max="45" step="0.25">
                </div>
                <div>
                    <label>Consigne éco (°C)</label>
                    <input type="number" id="order_eco" min="5" max="45" step="0.25">
                </div>
            </div>
            <button class="btn btn-primary" onclick="applyOrders()">✔️ Appliquer les consignes</button>
            <div id="cmd-status" style="font-size:.82rem;color:#4caf50;margin-top:8px;min-height:18px"></div>
        </div>

        <!-- Paramètres -->
        <div class="section">
            <h2 style="font-size:1rem;color:#90caf9;margin-bottom:4px">📶 WiFi et module</h2>
            <label>Nom du réseau (SSID)</label>
            <input type="text" id="wifi_ssid">
            <label>Mot de passe WiFi</label>
            <div class="pw-wrap">
                <input type="password" id="wifi_pass" placeholder="•••• inchangé si vide ••••">
                <button type="button" class="pw-eye" onclick="togglePw(this)" title="Afficher">👁️</button>
            </div>
            <div class="row">
                <div>
                    <label>Nom du device (hostname)</label>
                    <input type="text" id="hostname">
                </div>
                <div>
                    <label>Watchdog (s, 3 à 300)</label>
                    <input type="number" id="wdt_s" min="3" max="300">
                </div>
            </div>

            <h2 style="font-size:1rem;color:#90caf9;margin:20px 0 4px">📡 Broker MQTT</h2>
            <label>Adresse</label>
            <input type="text" id="mqtt_host">
            <label>Topic de publication (ex. warm/salon ; warm/app et warm/server réservés)</label>
            <input type="text" id="mqtt_topic">
            <div class="row">
                <div>
                    <label>Port</label>
                    <input type="number" id="mqtt_port" min="1" max="65535">
                </div>
                <div>
                    <label>Utilisateur</label>
                    <input type="text" id="mqtt_user">
                </div>
            </div>
            <label>Mot de passe MQTT</label>
            <div class="pw-wrap">
                <input type="password" id="mqtt_pass" placeholder="•••• inchangé si vide ••••">
                <button type="button" class="pw-eye" onclick="togglePw(this)" title="Afficher">👁️</button>
            </div>

            <button class="btn btn-primary" onclick="saveConfig()">💾 Enregistrer et redémarrer</button>
            <div id="cfg-status" style="font-size:.82rem;color:#4caf50;margin-top:8px;min-height:18px"></div>
        </div>

        <!-- OTA -->
        <div class="section">
            <h2 style="font-size:1rem;color:#90caf9;margin-bottom:12px">🔄 Mise à jour firmware (OTA)</h2>
            <input type="file" id="fw" accept=".bin" style="color:#9aa5b4;font-size:.85rem">
            <div id="progress-bar"></div>
            <div id="ota-status" style="font-size:.82rem;color:#4caf50;margin-top:8px;min-height:18px"></div>
            <button class="btn btn-success" onclick="uploadFirmware()">⬆️ Flasher</button>
        </div>

        <!-- Maintenance -->
        <div class="section">
            <h2 style="font-size:1rem;color:#ef9a9a;margin-bottom:8px">⚠️ Maintenance</h2>
            <button class="btn btn-off" onclick="reboot()">🔁 Redémarrer le module</button>
            <p style="font-size:.82rem;color:#7b8fa1;margin:16px 0 0">Efface tous les paramètres en flash et redémarre (WiFi coupé, reconfiguration via l'appli en Bluetooth).</p>
            <button class="btn btn-danger" onclick="confirmReset()">🗑️ Effacer et réinitialiser</button>
        </div>
    </div>

    <script>
    var state = {};
    var orders_filled = false;

    function val(id) { return document.getElementById(id).value; }
    function show(id, text) { document.getElementById(id).textContent = text; }
    function deg(v) { return (typeof v === 'number') ? v.toFixed(2) + ' °C' : '–'; }

    function refresh() {
        fetch('/state').then(r => r.json()).then(s => {
            state = s;
            show('st-power',   s.power ? 'Allumé' : 'Éteint');
            show('st-measure', s.error ? 'Capteur en erreur' : deg(s.measure));
            show('st-order',   deg(s.eco ? s.order_eco : s.order));
            show('st-heat',    s.heat ? '🔥 Active' : 'Coupée');
            show('st-eco',     s.eco ? 'Éco' : 'Normal');
            show('st-mqtt',    s.mqtt ? 'Connecté' : 'Déconnecté');
            show('btn-eco',    s.eco ? '☀️ Mode normal' : '🌿 Mode éco');
            show('btn-power',  s.power ? '⏻ Éteindre' : '⏻ Allumer');
            show('title',   s.hostname);
            document.title = s.hostname;   // nom du module dans l'onglet
            show('ip',      s.ip);
            show('version', s.version);
            if (!orders_filled) {
                // Consignes courantes (la page affiche sinon celles enregistrées en NVS)
                document.getElementById('order').value     = s.order;
                document.getElementById('order_eco').value = s.order_eco;
                orders_filled = true;
            }
        }).catch(() => { show('st-power', 'Module injoignable'); });
    }

    function command(data) {
        return fetch('/command', { method: 'POST',
                                   headers: {'Content-Type':'application/json'},
                                   body: JSON.stringify(data) })
        .then(r => r.text()).then(t => { show('cmd-status', t); refresh(); })
        .catch(() => { show('cmd-status', 'Erreur réseau'); });
    }

    function togglePower() {
        // Éteint, le module reste joignable : il se rallume d'ici
        if (state.power === false || confirm('Éteindre le radiateur ?')) {
            command({command: 'power', state: state.power === false});
        }
    }

    function toggleEco() {
        var eco = !state.eco;
        command({command: 'temp', eco: eco, order: eco ? state.order_eco : state.order});
    }

    function applyOrders() {
        command({command: 'orders', order: parseFloat(val('order')), order_eco: parseFloat(val('order_eco'))});
    }

    function reboot() {
        if (confirm('Redémarrer le module ?')) {
            command({command: 'reboot'});
        }
    }

    function saveConfig() {
        var data = {
            wifi_ssid:  val('wifi_ssid'),
            wifi_pass:  val('wifi_pass'),
            hostname:   val('hostname'),
            wdt_s:      parseInt(val('wdt_s')),
            mqtt_host:  val('mqtt_host'),
            mqtt_topic: val('mqtt_topic'),
            mqtt_port:  parseInt(val('mqtt_port')),
            mqtt_user:  val('mqtt_user'),
            mqtt_pass:  val('mqtt_pass')
        };
        var topic = data.mqtt_topic.trim();
        if (/[+#]/.test(topic) || ['warm/app', 'warm/server'].some(t => topic === t || topic.startsWith(t + '/'))) {
            show('cfg-status', 'Topic de publication refusé : warm/app et warm/server sont réservés');
            return;
        }
        if (!data.wifi_ssid && !confirm('SSID vide : le WiFi sera coupé au redémarrage (reconfiguration en Bluetooth). Continuer ?')) {
            return;
        }
        fetch('/save-config', { method: 'POST',
                                headers: {'Content-Type':'application/json'},
                                body: JSON.stringify(data) })
        .then(r => r.text()).then(t => { show('cfg-status', t); })
        .catch(() => { show('cfg-status', 'Erreur réseau'); });
    }

    function uploadFirmware() {
        var fw = document.getElementById('fw').files[0];
        if (!fw) {
            show('ota-status', 'Sélectionnez un fichier .bin');
            return;
        }
        var fd = new FormData();
        fd.append('update', fw);
        var xhr = new XMLHttpRequest();
        xhr.upload.addEventListener('progress', function(e) {
            if (e.lengthComputable) {
                var pct = Math.round(e.loaded / e.total * 100);
                document.getElementById('progress-bar').style.width = pct + '%';
                show('ota-status', 'Upload : ' + pct + '%');
            }
        });
        xhr.onload = function() {
            show('ota-status', xhr.status === 200 ? '✅ Flash réussi — redémarrage…' : '❌ Erreur : ' + xhr.responseText);
        };
        xhr.onerror = function() { show('ota-status', '❌ Erreur réseau'); };
        xhr.open('POST', '/update');
        xhr.send(fd);
    }

    function confirmReset() {
        if (confirm('Effacer toute la configuration et redémarrer ?\n\nLe WiFi sera coupé : reconfiguration via l\'appli en Bluetooth.')) {
            fetch('/reset', {method: 'POST'}).then(() => { show('cfg-status', 'Réinitialisation en cours…'); });
        }
    }

    function loadConfig() {
        fetch('/config').then(r => r.json()).then(c => {
            ['wifi_ssid', 'hostname', 'wdt_s', 'mqtt_host', 'mqtt_topic', 'mqtt_port', 'mqtt_user']
                .forEach(k => { document.getElementById(k).value = c[k]; });
        });
    }

    loadConfig();
    refresh();
    setInterval(refresh, 3000);
    </script>
</body>
</html>
)rawliteral";

// -------------------------------------------------------
//  Helpers
// -------------------------------------------------------
static WebServer*           server        = nullptr;
static app_command_callback on_command_cb = nullptr;
static app_state_callback   get_state_cb  = nullptr;
static void*                cb_context    = nullptr;

// Corps JSON de la requête POST courante ; répond 400 et retourne false sinon
static bool read_json_body(JsonDocument& doc, String& body) {

    if (!server->hasArg("plain")) {

        server->send(400, "text/plain", "Body manquant");
        return false;
    }
    body = server->arg("plain");
    if (deserializeJson(doc, body)) {

        server->send(400, "text/plain", "JSON invalide");
        return false;
    }
    return true;
}

// -------------------------------------------------------
//  OTA upload
// -------------------------------------------------------
// Fin de mise à jour (réussie ou non) : watchdog et Bluetooth rétablis
static void ota_finish(void) {

    esp_task_wdt_add(NULL);
    ble_resume();
}

static void route_ota_post(void) {

    server->sendHeader("Connection", "close");
    if (Update.isFinished() && !Update.hasError()) {

        server->send(200, "text/plain", "OK");
        delay(500);
        ESP.restart();
    }
    server->send(500, "text/plain", Update.hasError() ? Update.errorString() : "image incomplète");
}

static void route_ota_upload(void) {

    HTTPUpload& upload = server->upload();
    if (upload.status == UPLOAD_FILE_START) {

        // Tout l'envoi se fait dans ce seul appel de handleClient() : la
        // boucle ne nourrit plus le watchdog. Le Bluetooth (connexions de
        // l'appli) partage la radio avec le WiFi et ralentit fortement le
        // transfert : il est suspendu jusqu'à la fin. Une pause du WiFi ne
        // doit pas non plus abandonner l'envoi (5 s par défaut).
        esp_task_wdt_delete(NULL);
        ble_suspend();
        server->client().setTimeout(OTA_WEB_TIMEOUT_MS);
        Serial.printf("[OTA] Start: %s\n", upload.filename.c_str());
        if (!Update.begin(UPDATE_SIZE_UNKNOWN)) {

            Update.printError(Serial);
        }
    } else if (upload.status == UPLOAD_FILE_WRITE) {

        if (!Update.hasError() && (Update.write(upload.buf, upload.currentSize) != upload.currentSize)) {

            Update.printError(Serial);
        }
    } else if (upload.status == UPLOAD_FILE_END) {

        if (Update.end(true)) {

            Serial.printf("[OTA] Success: %u bytes\n", upload.totalSize);
        } else {

            Update.printError(Serial);
        }
        ota_finish();
    } else if (upload.status == UPLOAD_FILE_ABORTED) {

        Serial.printf("[OTA] Aborted after %u bytes\n", upload.totalSize);
        Update.abort();
        ota_finish();
    }
}

// -------------------------------------------------------
//  Envoi de la page par morceaux
// -------------------------------------------------------
// La page (~14 Ko) n'est pas copiée en RAM et le watchdog est nourri entre
// deux morceaux : le WiFi partage la radio avec le Bluetooth, et l'envoi en
// un seul bloc pouvait dépasser son délai (redémarrage du module).
#define PAGE_CHUNK_SIZE 1024

static void send_page(PGM_P page, const String& hostname) {

    static const char PLACEHOLDER[] = "%HOSTNAME%";
    server->setContentLength(CONTENT_LENGTH_UNKNOWN);
    server->send(200, "text/html", "");
    const char* cursor = page;
    while (true) {
        const char* mark = strstr(cursor, PLACEHOLDER);
        size_t length = (mark != nullptr) ? (size_t)(mark - cursor) : strlen(cursor);
        while (length > 0) {
            // Jamais de morceau vide : il terminerait la réponse
            size_t chunk = (length < PAGE_CHUNK_SIZE) ? length : PAGE_CHUNK_SIZE;
            server->sendContent(cursor, chunk);
            esp_task_wdt_reset();
            cursor += chunk;
            length -= chunk;
        }
        if (mark == nullptr) {
            break;
        }
        if (hostname.length() > 0) {
            server->sendContent(hostname);
        }
        cursor += strlen(PLACEHOLDER);
    }
    server->sendContent("", 0); // fin de la réponse
}

// -------------------------------------------------------
//  Routes
// -------------------------------------------------------
static void setup_portal_routes(void) {

    // Page principale
    server->on("/", HTTP_GET, []() {

        // Nom du module dans le titre (onglet) et l'en-tête dès l'affichage
        String hostname = g_config.hostname;
        hostname.replace("&", "&amp;");
        hostname.replace("<", "&lt;");
        hostname.replace(">", "&gt;");
        send_page(PAGE_PORTAL, hostname);
    });

    // Config réseau/système (sans les mots de passe), pour pré-remplir la page
    server->on("/config", HTTP_GET, []() {

        JsonDocument doc;
        config_to_json(doc);
        String out;
        serializeJson(doc, out);
        server->send(200, "application/json", out);
    });

    // État courant (rafraîchi périodiquement par la page)
    server->on("/state", HTTP_GET, []() {

        JsonDocument doc;
        if (get_state_cb) {

            get_state_cb(cb_context, doc);
        }
        String out;
        serializeJson(doc, out);
        server->send(200, "application/json", out);
    });

    // Commandes (mêmes JSON que MQTT et BLE)
    server->on("/command", HTTP_POST, []() {

        JsonDocument doc;
        String body;
        if (!read_json_body(doc, body)) {

            return;
        }
        String result = "Commande non supportée";
        bool ok = doc.containsKey("command") && on_command_cb && on_command_cb(cb_context, doc, result);
        server->send(ok ? 200 : 400, "text/plain", result);
    });

    // OTA
    server->on("/update", HTTP_POST, route_ota_post, route_ota_upload);

    // Sauvegarde de la config réseau/système (WiFi, hostname, WDT, MQTT) puis redémarrage
    server->on("/save-config", HTTP_POST, []() {

        JsonDocument doc;
        String body, error;
        if (!read_json_body(doc, body)) {

            return;
        }
        if (!config_update_from_json(body, error)) {

            server->send(400, "text/plain", error);
            return;
        }
        config_save();
        server->send(200, "text/plain", "✅ Enregistré — redémarrage dans 2 s…");
        delay(2000);
        ESP.restart();
    });

    // Reset NVS
    server->on("/reset", HTTP_POST, []() {

        server->send(200, "text/plain", "Réinitialisation en cours…");
        delay(500);
        config_reset(); // efface NVS et reboot
    });

    // Favicon silencieux
    server->on("/favicon.ico", HTTP_GET, []() {

        server->send(204);
    });
}

// -------------------------------------------------------
//  API publique
// -------------------------------------------------------
void webportal_set_app(app_command_callback on_command, app_state_callback get_state, void* context) {

    on_command_cb = on_command;
    get_state_cb  = get_state;
    cb_context    = context;
}

void webportal_setup(void) {

    if (server != nullptr) {

        return;
    }
    server = new WebServer(80);
    setup_portal_routes();
    server->begin();
    Serial.println("[WebPortal] http://" + WiFi.localIP().toString());
}

void webportal_loop(void) {

    if (server != nullptr) {

        server->handleClient();
    }
}
