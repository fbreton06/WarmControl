#include <ArduinoJson.h>
#include <WebServer.h>
#include <Update.h>
#include <esp_task_wdt.h>
#include "globals.h"

// -------------------------------------------------------
//  CSS + JS partagés
// -------------------------------------------------------
static const char STYLE[] PROGMEM = R"rawliteral(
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
)rawliteral";

// -------------------------------------------------------
//  Page 1 — Mode AP : configuration WiFi
// -------------------------------------------------------
static const char PAGE_AP[] PROGMEM = R"rawliteral(
<!DOCTYPE html>
<html>
<head>
    %STYLE%
    <title>AP Radiator</title>
</head>
<body>
    <div class="card">
        <h1>⚙️ Configuration WiFi</h1>
        <p class="sub">Connectez l'ESP32 à votre réseau</p>
        <span class="badge ap">Mode Access Point</span>

        <label>Nom du réseau (SSID)</label>
        <input type="text" id="wifi_ssid" placeholder="MonReseau" required>

        <label>Mot de passe WiFi</label>
        <div class="pw-wrap">
            <input type="password" id="wifi_pass" placeholder="••••••••">
            <button type="button" class="pw-eye" onclick="togglePw(this)" title="Afficher">👁️</button>
        </div>

        <label>Nom du device (hostname)</label>
        <input type="text" id="hostname" placeholder="warm_test" value="%HOSTNAME%">

        <!-- MQTT -->
        <div class="section">
            <h2 style="font-size:1rem;color:#90caf9;margin-bottom:4px">📡 Broker MQTT</h2>
            <label>Adresse</label>
            <input type="text" id="mqtt_host" value="%MQTT_HOST%">
        </div>

        <!-- Watchdog -->
        <div class="section">
            <h2 style="font-size:1rem;color:#90caf9;margin-bottom:4px">⏱️ Watchdog</h2>
            <label>Timeout (secondes, min 3)</label>
            <input type="number" id="wdt_s" min="3" max="300" value="%WDT_S%">
        </div>

        <button class="btn btn-primary" onclick="saveWifi()">💾 Save and restart</button>
        <div id="cfg-status" style="font-size:.82rem;color:#4caf50;margin-top:8px;min-height:18px"></div>

    </div>
    <script>
    function saveWifi() {
        var data = {
            wifi_ssid: document.getElementById('wifi_ssid').value,
            wifi_pass: document.getElementById('wifi_pass').value,
            hostname: document.getElementById('hostname').value,
            mqtt_host: document.getElementById('mqtt_host').value,
            wdt_s: parseInt(document.getElementById('wdt_s').value)
        };
        let status = document.getElementById('cfg-status');
        fetch('/save-wifi', {   method: 'POST',
                                headers: {'Content-Type':'application/json'},
                                body: JSON.stringify(data)
                            }
        )
        .then(result => result.text().then(text => {
            status.textContent = text;
            if (result.redirected) {
              window.location.href = result.url;    // suit la redirection
            } else {
              window.location.href = '/';           // force le rechargement de la racine
            }
        }))
        .catch(() => { status.textContent = 'Erreur réseau'; });
    }
    </script>
</body>
</html>
)rawliteral";

// -------------------------------------------------------
//  Page 2 — Mode connecté : portail avancé
// -------------------------------------------------------
static const char PAGE_PORTAL[] PROGMEM = R"rawliteral(
<!DOCTYPE html>
<html>
<head>
    %STYLE%
    <title>Radiator config</title>
</head>
<body>
    <div class="card">
        <h1>🌡️ %HOSTNAME%</h1>
        <p class="sub">Portail de configuration</p>
        <span class="badge sta">WiFi connecté — %IP_ADDR%</span>
        <p class="version">Firmware : <strong>%VERSION%</strong></p>

        <!-- OTA -->
        <div class="section">
            <h2 style="font-size:1rem;color:#90caf9;margin-bottom:12px">🔄 Mise à jour firmware (OTA)</h2>
            <input type="file" id="fw" accept=".bin" style="color:#9aa5b4;font-size:.85rem">
            <div id="progress-bar"></div>
            <div id="ota-status" style="font-size:.82rem;color:#4caf50;margin-top:8px;min-height:18px"></div>
            <button class="btn btn-success" onclick="uploadFirmware()">⬆️ Flasher</button>
        </div>

        <!-- Températures -->
        <div class="section">
            <h2 style="font-size:1rem;color:#90caf9;margin-bottom:4px">🌡️ Températures de consigne</h2>
            <div class="row">
                <div>
                    <label>Consigne normale (°C)</label>
                    <input type="number" id="temp_ref" min="5" max="45" step="0.25" value="%TEMP_REF%">
                </div>
                <div>
                    <label>Consigne éco (°C)</label>
                    <input type="number" id="temp_eco" min="5" max="45" step="0.25" value="%TEMP_ECO%">
                </div>
            </div>
        </div>

        <!-- MQTT -->
        <div class="section">
            <h2 style="font-size:1rem;color:#90caf9;margin-bottom:4px">📡 Broker MQTT</h2>
            <label>Adresse</label>
            <input type="text" id="mqtt_host" value="%MQTT_HOST%">
            <label>Topic de publication</label>
            <input type="text" id="mqtt_topic" value="%MQTT_TOPIC%">
            <div class="row">
                <div>
                    <label>Port</label>
                    <input type="number" id="mqtt_port" min="1" max="65535" value="%MQTT_PORT%">
                </div>
                <div>
                    <label>Utilisateur</label>
                    <input type="text" id="mqtt_user" value="%MQTT_USER%">
                </div>
            </div>
            <label>Mot de passe MQTT</label>
            <div class="pw-wrap">
                <input type="password" id="mqtt_pass" placeholder="•••• inchangé si vide ••••">
                <button type="button" class="pw-eye" onclick="togglePw(this)" title="Afficher">👁️</button>
            </div>
        </div>

        <button class="btn btn-primary" onclick="saveConfig()">💾 Enregistrer la configuration</button>
        <div id="cfg-status" style="font-size:.82rem;color:#4caf50;margin-top:8px;min-height:18px"></div>

        <!-- Reset -->
        <div class="section">
            <h2 style="font-size:1rem;color:#ef9a9a;margin-bottom:8px">⚠️ Réinitialisation</h2>
            <p style="font-size:.82rem;color:#7b8fa1;margin-bottom:12px">Efface tous les paramètres en flash et redémarre en mode AP.</p>
            <button class="btn btn-danger" onclick="confirmReset()">🗑️ Effacer et réinitialiser</button>
        </div>
    </div>

    <script>
    function uploadFirmware() {
        var fw = document.getElementById('fw').files[0];
        if (!fw) {
            document.getElementById('ota-status').textContent='Sélectionnez un fichier .bin';
            return;
        }
        var fd = new FormData();
        fd.append('update', fw);
        var xhr = new XMLHttpRequest();
        xhr.upload.addEventListener('progress',function(e){
            if(e.lengthComputable){
                var pct = Math.round(e.loaded/e.total*100);
                document.getElementById('progress-bar').style.width=pct+'%';
                document.getElementById('ota-status').textContent='Upload : '+pct+'%';
            }
        });
        xhr.onload = function() {
            document.getElementById('ota-status').textContent=xhr.status===200?'✅ Flash réussi — redémarrage…':'❌ Erreur : '+xhr.responseText;
        };
        xhr.onerror = function() {
            document.getElementById('ota-status').textContent='❌ Erreur réseau';
        };
        xhr.open('POST','/update');
        xhr.send(fd);
    }

    function saveConfig() {
        var data = {
              temp_ref: parseFloat(document.getElementById('temp_ref').value),
              temp_eco: parseFloat(document.getElementById('temp_eco').value),
              mqtt_host: document.getElementById('mqtt_host').value,
              mqtt_topic: document.getElementById('mqtt_topic').value,
              mqtt_port: parseInt(document.getElementById('mqtt_port').value),
              mqtt_user: document.getElementById('mqtt_user').value,
              mqtt_pass: document.getElementById('mqtt_pass').value
        };
        let status = document.getElementById('cfg-status');
        fetch('/save-config', {   method: 'POST',
                                  headers: {'Content-Type':'application/json'},
                                  body: JSON.stringify(data)
                              }
        )
        .then(result => result.text()).then(text => { status.textContent=text; })
        .catch(() => { status.textContent='Erreur réseau'; });
    }

    function confirmReset() {
        if (confirm('Effacer toute la configuration et redémarrer en mode AP ?')) {
            fetch('/reset',{method:'POST'}).then(() => {
                document.getElementById('cfg-status').textContent='Réinitialisation en cours…';
            });
        }
    }
    </script>
</body>
</html>
)rawliteral";

// -------------------------------------------------------
//  Helpers
// -------------------------------------------------------
static WebServer* server = nullptr;

static String build_ap_page(void) {

    String page = FPSTR(STYLE);
    String full = FPSTR(PAGE_AP);
    full.replace("%STYLE%", page);
    full.replace("%HOSTNAME%", g_config.hostname);
    full.replace("%MQTT_HOST%", g_config.mqtt_host);
    full.replace("%WDT_S%",     String(g_config.wdt_s));
    return full;
}

static String build_portal_page(void) {

    String page = FPSTR(STYLE);
    String full = FPSTR(PAGE_PORTAL);
    full.replace("%STYLE%",     page);
    full.replace("%HOSTNAME%",  g_config.hostname);
    full.replace("%IP_ADDR%",   wifi_get_ip_address());
    full.replace("%VERSION%",   VERSION);
    full.replace("%MQTT_HOST%", g_config.mqtt_host);
    full.replace("%MQTT_TOPIC%", g_config.mqtt_topic);
    full.replace("%MQTT_PORT%", String(g_config.mqtt_port));
    full.replace("%MQTT_USER%", g_config.mqtt_user);
    full.replace("%TEMP_REF%",  String(g_config.temp_ref,  2));
    full.replace("%TEMP_ECO%",  String(g_config.temp_eco,  2));
    return full;
}

// -------------------------------------------------------
//  OTA upload
// -------------------------------------------------------
static void route_ota_post(void) {

    server->sendHeader("Connection", "close");
    server->send(200, "text/plain", Update.hasError() ? "FAIL" : "OK");
    ESP.restart();
}

static void route_ota_upload(void) {

    HTTPUpload& upload = server->upload();
    if (upload.status == UPLOAD_FILE_START) {

        esp_task_wdt_delete(NULL);
        Serial.printf("[OTA] Start: %s\n", upload.filename.c_str());
        if (!Update.begin(UPDATE_SIZE_UNKNOWN)) {

            Update.printError(Serial);
        }
    } else if (upload.status == UPLOAD_FILE_WRITE) {

        if (Update.write(upload.buf, upload.currentSize) != upload.currentSize) {

            Update.printError(Serial);
        }
    } else if (upload.status == UPLOAD_FILE_END) {

        if (Update.end(true)) {

            Serial.printf("[OTA] Success: %u bytes\n", upload.totalSize);
        } else {

            Update.printError(Serial);
        }
        esp_task_wdt_add(NULL);
    }
}

// -------------------------------------------------------
//  Routes mode AP
// -------------------------------------------------------
static void setup_ap_routes(void) {

    // Main page
    server->on("/", HTTP_GET, []() {

        server->send(200, "text/html", build_ap_page());
    });

    // Save WIFI station SSI / WIFI station password / MQTT broker address / hostname and reboot
    server->on("/save-wifi", HTTP_POST, []() {

        if (!server->hasArg("plain")) {

            server->send(400, "text/plain", "Body manquant");
            return;
        }
        String body = server->arg("plain");

        JsonDocument doc;
        //Serial.println("body=" + body);
        DeserializationError err = deserializeJson(doc, body);
        if (err) {

            Serial.println("err");
            server->send(400, "text/plain", "JSON invalide");
            return;
        }
        if (doc.containsKey("wifi_ssid")) {

            String wifi_ssid = doc["wifi_ssid"].as<String>();
            Serial.println("SSID: " + wifi_ssid);
            if (wifi_ssid.isEmpty()) {

                server->send(400, "text/plain", "SSID requis");
                return;
            }
            g_config.wifi_ssid = wifi_ssid;
        }
        if (doc.containsKey("wifi_pass")) {

            g_config.wifi_pass = doc["wifi_pass"].as<String>();
        }
        if (doc.containsKey("hostname")) {

            String hostname = doc["hostname"].as<String>();
            Serial.println("Host name: " + hostname);
            if (!hostname.isEmpty()) {

                g_config.hostname = hostname;
            }
        }
        if (doc.containsKey("mqtt_host") && !doc["mqtt_host"].as<String>().isEmpty()) {

            g_config.mqtt_host = doc["mqtt_host"].as<String>();
            Serial.println("MQTT host: " + g_config.mqtt_host);
        }
        if (doc.containsKey("wdt_s")) {

            uint value = doc["wdt_s"].as<uint>();
            if (value >= 3 && value <= 300) {

                g_config.wdt_s = value;
            }
            Serial.println("WDT(s): " + g_config.wdt_s);
        }
        config_save();
        server->send(200, "text/plain", "✅ Saved — restart in 2s…");
        delay(2000);
        ESP.restart();
    });

    // Favicon silencieux
    server->on("/favicon.ico", HTTP_GET, []() {

        server->send(204);
    });
}

// -------------------------------------------------------
//  Routes mode connecté
// -------------------------------------------------------
static void setup_portal_routes(void) {

    // Page principale
    server->on("/", HTTP_GET, []() {

        server->send(200, "text/html", build_portal_page());
    });

    // OTA
    server->on("/update", HTTP_POST, route_ota_post, route_ota_upload);

    // Sauvegarde config (WDT, MQTT)
    server->on("/save-config", HTTP_POST, []() {

        if (!server->hasArg("plain")) {

            server->send(400, "text/plain", "Body manquant");
            return;
        }
        String body = server->arg("plain");

        JsonDocument doc;
        //Serial.println("body=" + body);
        DeserializationError err = deserializeJson(doc, body);
        if (err) {

            server->send(400, "text/plain", "JSON invalide");
            return;
        }

        bool changed = false;
        if (doc.containsKey("mqtt_host") && !doc["mqtt_host"].as<String>().isEmpty()) {

            g_config.mqtt_host = doc["mqtt_host"].as<String>();
            changed = true;
        }
        if (doc.containsKey("mqtt_topic")) {

            g_config.mqtt_topic = doc["mqtt_topic"].as<String>();
            changed = true;
        }
        if (doc.containsKey("mqtt_port")) {

            uint value = doc["mqtt_port"].as<uint>();
            if (value > 0 && value < 65536) {

                g_config.mqtt_port = value;
                changed = true;
            }
        }
        if (doc.containsKey("mqtt_user")) {

            g_config.mqtt_user = doc["mqtt_user"].as<String>();
            changed = true;
        }
        // Password update only if non-empty
        if (doc.containsKey("mqtt_pass") && !doc["mqtt_pass"].as<String>().isEmpty()) {

            g_config.mqtt_pass = doc["mqtt_pass"].as<String>();
            changed = true;
        }
        // Password update only if non-empty
        if (doc.containsKey("wifi_pass") && !doc["wifi_pass"].as<String>().isEmpty()) {

            g_config.wifi_pass = doc["wifi_pass"].as<String>();
            changed = true;
        }
        if (doc.containsKey("temp_ref")) {

            double value = doc["temp_ref"].as<double>();
            if (value >= 5.0 && value <= 45.0) {

                g_config.temp_ref = value;
                changed = true;
            }
        }
        if (doc.containsKey("temp_eco")) {

            double value = doc["temp_eco"].as<double>();
            if (value >= 5.0 && value <= 45.0) {

                g_config.temp_eco = value;
                changed = true;
            }
        }

        if (changed) {

            config_save();
            server->send(200, "text/plain", "✅ Configuration enregistrée");
        } else {

            server->send(200, "text/plain", "Aucun changement valide");
        }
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
void webportal_setup(bool ap_mode) {

    // Tear down any previous server (e.g. on a runtime STA→AP switch) so its
    // listening socket on port 80 is released before we bind a new one.
    if (server != nullptr) {

        server->stop();
        delete server;
        server = nullptr;
    }
    server = new WebServer(80);
    if (ap_mode) {

        setup_ap_routes();
        Serial.println("[WebPortal] AP mode — http://" AP_IP);
    } else {

        setup_portal_routes();
        Serial.println("[WebPortal] STA mode — http://" + wifi_get_ip_address());
    }
    server->begin();
}

void webportal_loop(void) {

    if (server != nullptr) {

        server->handleClient();
    }
}
