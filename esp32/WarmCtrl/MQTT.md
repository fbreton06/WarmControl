# Protocole MQTT — Esp32Radiat

Documentation des messages MQTT échangés par le firmware du radiateur connecté.

## Topics & connexion

| | Valeur | Remarque |
|---|---|---|
| **Topic du module** | `<mqtt_topic>` (« topic de publication », ex. `warm/salon`) | adresse du module : il reçoit ses commandes sous `<mqtt_topic>/#` et la met dans le champ `source` de tout ce qu'il publie |
| **Appli** | `warm/app` (fixe) | les modules y publient leurs événements et les réponses aux commandes de l'appli |
| **Serveur** | `warm/server` (fixe) | idem pour le serveur |
| **Client ID** | `<hostname>` | |
| **Auth** | `<mqtt_user>` / `<mqtt_pass>` | Optionnel (selon config) |

- `hostname`, `mqtt_topic`, `mqtt_user`, `mqtt_pass`, `mqtt_host`, `mqtt_port` sont configurés via l'appli (Bluetooth) ou le portail web et persistés en NVS.
- Le device ne tente de se connecter au broker que si le WiFi est connecté, au plus toutes les 5 s (`MQTT_RETRY_MS`).
- `warm/app` et `warm/server` (et tout topic en dessous), ainsi que les jokers `+` et `#`, sont **refusés** comme topic de publication (appli, portail, firmware).
- ⚠️ Si `mqtt_topic` est **vide**, le module n'a pas d'adresse : il ne reçoit aucune commande et ne publie rien.

| Message | Topic | Contenu |
|---|---|---|
| Commande | `<mqtt_topic>/<commande>` | `{"command":…, "source":"<topic de l'expéditeur>", "id":…, …}` (`id` facultatif) |
| Réponse | `<source>/<commande>` | `action` = la commande, `source` = `<mqtt_topic>`, `ok`, `message`, `id` de la commande (s'il y en a un), + l'état (voir plus bas) |
| Événement non sollicité | `warm/server/<nom>` **et** `warm/app/<nom>` | `<nom>` = `<mqtt_topic>` sans son premier niveau (`warm/salon` → `warm/server/salon` et `warm/app/salon`) ; type dans le champ `action`, voir « Messages publiés » |

## Ping (appli)

L'appli pingue chaque radiateur dont elle connaît le topic, dès la connexion au broker puis toutes les 15 s. Elle apprend ce topic du champ `topic` de l'état Bluetooth, ou du premier message MQTT dont le `name` (hostname) est le nom du radiateur dans sa liste, par exemple l'événement `online` publié par le module à chaque connexion au broker :

```
warm/salon/ping   {"command":"ping","source":"warm/app","id":"9f3a1c2e-0"}
warm/app/ping     {"version":"V3.0.5","ok":true,"message":"V3.0.5","id":"9f3a1c2e-0","action":"ping","source":"warm/salon","name":"salonwarmctrl"}
```

Plusieurs applis (sur des appareils différents) partagent `warm/app` : chacune reçoit les réponses de toutes, et s'en sert pour l'état. Chaque commande porte un `id` « `<instance>-<n>` », `<instance>` étant tiré au hasard au lancement de l'appli ; le module le renvoie tel quel, et seule l'appli qui reconnaît son préfixe affiche le résultat (`ok`, `message`).

Un module qui répond (en moins de 4 s) est lu et commandé par MQTT : l'appli lui demande alors son état complet (`info`) puis suit ses événements sur `warm/app/#`. Sans réponse, elle se rabat sur le Bluetooth. Un radiateur éteint reste joignable et répond.

## Champs communs (publication)

Tout message publié (événement ou réponse) contient, ajoutés automatiquement :

| Champ | Type | Valeur |
|---|---|---|
| `action` | string | type du message (voir ci-dessous), ou commande à laquelle il répond |
| `source` | string | `<mqtt_topic>` du device émetteur (où lui répondre) |
| `name` | string | `<hostname>` du device émetteur |

---

## 📤 Messages PUBLIÉS (événements)

Publiés sous `warm/server/<nom>` et `warm/app/<nom>`, où `<nom>` est `<mqtt_topic>` sans son premier niveau (`warm/salon` → `warm/server/salon` et `warm/app/salon` ; sans `/`, le topic entier). Le type d'événement est dans le champ `action`.

### `online` — connexion au broker
Émis à chaque connexion (ou reconnexion) au broker.

| Champ | Type | Description |
|---|---|---|
| `version` | string | version du firmware |
| `power` | bool | radiateur allumé |

```json
{"action":"online","source":"warm/salon","name":"warm_test","version":"V3.0.5","power":true}
```

### `power` — état marche/arrêt
Émis à chaque changement marche/arrêt (bouton PWR, ou commande `power`).

| Champ | Type | Description |
|---|---|---|
| `state` | bool | `true` = allumé, `false` = éteint |

```json
{"action":"power","source":"warm/salon","name":"warm_test","state":true}
```

### `temp` — consigne modifiée
Émis à chaque pas inc/dec et à chaque bascule du mode éco aux boutons, ainsi qu'après une commande `temp` ou `orders` reçue en MQTT, en Bluetooth ou sur le portail web (depuis V3.0.5). Pour une commande MQTT, l'événement n'est pas envoyé à l'expéditeur, qui a déjà la réponse avec l'état complet : une commande du serveur est annoncée à l'appli (`warm/app/<nom>`), une commande de l'appli au serveur (`warm/server/<nom>`) ; une commande Bluetooth ou web aux deux.

| Champ | Type | Description |
|---|---|---|
| `eco` | bool | mode éco actif |
| `order` | double | consigne **active** (éco si mode éco, sinon normale) |

```json
{"action":"temp","source":"warm/salon","name":"warm_test","eco":false,"order":19.25}
```

### `meas` — température mesurée
Émis après stabilisation d'une nouvelle mesure (≈ `STAB_TEMP_PERIOD_MS` après un changement de valeur).

| Champ | Type | Description |
|---|---|---|
| `measure` | double | température mesurée (°C) |

```json
{"action":"meas","source":"warm/salon","name":"warm_test","measure":18.80}
```

### `error` — état du capteur de température
Émis **une seule fois par transition** d'état d'erreur du capteur.

| Champ | Type | Description |
|---|---|---|
| `error` | bool | `true` = capteur en erreur (≈ 1 h de lectures invalides), `false` = capteur rétabli |

```json
{"action":"error","source":"warm/salon","name":"warm_test","error":true}
```

### `heat` — état du relais de chauffe
Émis à **chaque changement d'état** du relais (transition ON/OFF uniquement).

| Champ | Type | Description |
|---|---|---|
| `heat` | bool | `true` = chauffe active, `false` = chauffe coupée |

```json
{"action":"heat","source":"warm/salon","name":"warm_test","heat":true}
```

---

## 📥 Messages REÇUS (commandes)

Publiés vers `<mqtt_topic>/<commande>`. La commande est le champ `command` du JSON ou, à défaut, le dernier niveau du topic. Le champ `source` donne le topic de l'expéditeur (`warm/app` pour l'appli, `warm/server` pour le serveur ; `warm/server` s'il est absent) : la réponse y est publiée, sous `<source>/<commande>`. Le champ facultatif `id` (chaîne ou nombre) est recopié tel quel dans la réponse : l'expéditeur y reconnaît la réponse à sa commande quand plusieurs clients partagent le même topic de réponse.

Réponse : `action`, `source`, `name`, `ok` (commande acceptée), `message` (texte lisible), `id` (si la commande en avait un) et l'**état complet** après la commande (mêmes champs que STATE en Bluetooth, voir plus bas), sauf pour `ping` qui ne renvoie que `version`.

```json
{"version":"V3.0.5","hostname":"warm_test","ip":"192.168.1.40","wifi":"connected","mqtt":true,"topic":"warm/salon",
 "power":true,"eco":false,"order":20.0,"order_eco":17.5,"measure":18.8,"heat":false,"error":false,
 "ok":true,"message":"Consignes appliquées","action":"orders","source":"warm/salon","name":"warm_test"}
```

### `ping` — joignable ?
Réponse : `version` (révision du firmware).

```json
{"command":"ping","source":"warm/app"}
```

### `power` — allumer / éteindre

| Champ | Type | Description |
|---|---|---|
| `command` | string | `"power"` |
| `state` | bool ou string | `false`, `"false"` ou `"0"` → éteint ; toute autre valeur → allumé |

```json
{"command":"power","state":"false"}
```

À l'arrêt, la chauffe et l'écran sont coupés, mais le module reste joignable (MQTT, Bluetooth, web) : une commande `power` à `true` le rallume.

### `temp` — régler la consigne

| Champ | Type | Description |
|---|---|---|
| `command` | string | `"temp"` |
| `eco` | bool ou string | `false`, `"false"` ou `"0"` → mode éco off ; sinon on |
| `order` | nombre ou string | facultatif (V3.0.5) : nouvelle consigne (convertie en double) |

`eco` est requis. Avec `order`, la consigne s'applique à la consigne active selon le mode éco choisi. Sans `order` (depuis V3.0.5), seul le mode éco change : les deux consignes sont conservées (réponse « Mode éco appliqué »). Les firmwares antérieurs refusent `temp` sans `order` (`ok:false`).

```json
{"command":"temp","eco":"0","order":"20.5"}
```

```json
{"command":"temp","eco":true}
```

### `orders` — régler les deux consignes

| Champ | Type | Description |
|---|---|---|
| `command` | string | `"orders"` |
| `order` | nombre | consigne **normale** (bornée à 5…45 °C) |
| `order_eco` | nombre | consigne **éco** (bornée à 5 °C…consigne normale) |

Le mode éco n'est pas modifié.

```json
{"command":"orders","order":20.0,"order_eco":17.5}
```

### `info` — demander l'état complet
Réponse : l'état complet (`order` = consigne **normale**, `order_eco` = consigne **éco**, `version`…).

```json
{"command":"info","source":"warm/server"}
```

### `reboot` — redémarrer
Redémarre l'ESP32 (après ~2 s, sans bloquer la régulation entre-temps).

```json
{"command":"reboot"}
```

### Messages ignorés
Un JSON invalide, un message sans commande (ni `command` ni sous-topic, ou avec un champ `action` : réponse ou événement), ou dont la `source` est le topic du module lui-même (boucle), est **ignoré** (simple trace série). Une commande inconnue ou incomplète reçoit une réponse `ok:false`.

---

## Notes d'implémentation

- Côté **réception**, `state`/`eco` sont convertis en chaîne puis comparés (en minuscules) à `"false"`/`"0"` : booléens JSON et chaînes sont acceptés. Côté **publication**, `state`/`eco`/`error`/`heat` sont des **booléens JSON** natifs.
- Les consignes et le mode éco sont **sauvegardés en NVS** automatiquement 10 s (`ORDER_SAVE_DELAY_MS`) après le dernier changement, quelle que soit son origine (boutons, MQTT, Bluetooth, web), ainsi qu'à l'extinction. Depuis V3.0.5, y compris quand le radiateur est éteint : un réglage reçu à l'arrêt survit à une coupure secteur.
- En **mode éco**, le `order` de l'événement `temp` (consigne active) vaut la consigne éco ; l'état complet distingue toujours `order` (normale) et `order_eco` (éco).
- Le device ne publie que si la connexion au broker est établie **et** `mqtt_topic` non vide.

---

## Bluetooth LE et portail web

Les mêmes commandes (`ping`, `power`, `temp`, `orders`, `info`, `reboot`) sont acceptées :

- **en Bluetooth** (appli `warm_ctrl_app`), par écriture sur la caractéristique COMMAND ;
- **sur le portail web** (`http://<ip>/` ou `http://<hostname>.local/`), par `POST /command` avec le JSON en corps.

Service BLE `6e1d1001-8b4f-4c1a-9a3e-b3d1c0ffee02` (nom annoncé : `<hostname>`), actif en permanence sauf pendant une mise à jour par le portail web (suspendu pour laisser la radio au WiFi) :

| Caractéristique | UUID | Propriétés | Contenu |
|---|---|---|---|
| CONFIG | `6e1d1002-…` | read / write | config réseau/système en JSON (`hostname`, `wdt_s`, `wifi_ssid`, `mqtt_host`, `mqtt_port`, `mqtt_user`, `mqtt_topic` ; écriture : + `wifi_pass`, `mqtt_pass`, ignorés si vides) → sauvegarde puis redémarrage |
| STATE | `6e1d1003-…` | notify | état du radiateur (voir ci-dessous), notifié à chaque changement et après chaque commande |
| COMMAND | `6e1d1004-…` | write | commande JSON, + `ota_begin` / `ota_end` / `ota_abort` |
| STATUS | `6e1d1005-…` | notify | `{"ok":bool,"message":"…"}` après chaque écriture CONFIG ou COMMAND |
| OTA | `6e1d1006-…` | write | morceaux successifs de l'image firmware (≤ MTU − 3 octets, écriture avec réponse) |

État (STATE en BLE, `GET /state` sur le portail) :

```json
{"version":"V3.0.5","hostname":"warm_test","ip":"192.168.1.40","wifi":"connected","mqtt":true,"topic":"warm/salon","power":true,
 "eco":false,"order":19.0,"order_eco":17.0,"measure":18.8,"heat":false,"error":false}
```

`topic` est le topic MQTT du module (son topic de publication). `measure` vaut `null` tant que le module n'a pas lu son capteur depuis son démarrage (les firmwares précédents annonçaient alors 0) ; la première lecture est ensuite publiée par un événement `meas`, même à 0 °C. Pendant ce délai, la régulation est suspendue et la chauffe coupée. `ip` est vide tant que le WiFi n'est pas connecté. Sans SSID, le WiFi est coupé : il n'y a plus de mode AP, la configuration se fait alors en Bluetooth.

`wifi` vaut `connected`, `connecting` (connexion en cours : le module réessaie toutes les 30 s, `WIFI_RETRY_MS`, au démarrage comme après une coupure) ou `off` (pas de SSID configuré). Un changement d'état du WiFi est notifié aussitôt sur STATE.

Mise à jour du firmware en Bluetooth :

1. COMMAND `{"command":"ota_begin","size":<octets>,"md5":"<md5 hex de l'image>"}` → STATUS ok ;
2. écritures successives de l'image sur OTA (une erreur d'écriture est signalée par STATUS `ok:false`) ;
3. COMMAND `{"command":"ota_end"}` → le module vérifie la taille et le MD5, répond sur STATUS puis redémarre sur la nouvelle image.

Une déconnexion ou `{"command":"ota_abort"}` annule la mise à jour en cours.

Mise à jour par le portail web : `POST /update` (formulaire, fichier `.bin`). Pendant l'envoi, le Bluetooth est suspendu (il partage la radio avec le WiFi et ralentissait fortement le transfert) et une pause du flux jusqu'à 20 s est tolérée (`OTA_WEB_TIMEOUT_MS`). Réponse `200 OK` puis redémarrage si l'image est valide, sinon `500` avec l'erreur (le Bluetooth reprend, pas de redémarrage).

La page du portail est envoyée par morceaux (encodage `chunked`), en nourrissant le watchdog entre chaque : envoyée d'un bloc, elle pouvait dépasser son délai quand le WiFi est ralenti par le Bluetooth, et le module redémarrait. Le watchdog (`wdt_s`, 3…300 s) vaut 15 s par défaut ; au premier démarrage de ce firmware, un ancien réglage à 5 s (l'ancien défaut) passe à 15 s, toute autre valeur est conservée.
