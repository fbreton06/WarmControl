# Protocole MQTT — Esp32Radiat

Documentation des messages MQTT échangés par le firmware du radiateur connecté.

## Topics & connexion

| | Valeur | Remarque |
|---|---|---|
| **Abonnement (RX)** | `<hostname>/#` | Toutes les commandes arrivent sous ce préfixe |
| **Publication (TX)** | `<mqtt_topic>` | **Topic unique** pour tous les messages sortants |
| **Client ID** | `<hostname>` | |
| **Auth** | `<mqtt_user>` / `<mqtt_pass>` | Optionnel (selon config) |

- `hostname`, `mqtt_topic`, `mqtt_user`, `mqtt_pass`, `mqtt_host`, `mqtt_port` sont configurés via le portail web et persistés en NVS.
- ⚠️ **Asymétrie volontaire** : le device **écoute** sur `<hostname>/#` mais **publie** sur `<mqtt_topic>` (en général distinct, ex. un topic amont partagé). Les messages publiés s'auto-identifient via le champ `name`.
- ⚠️ Si `mqtt_topic` est **vide**, aucune publication n'a lieu (mais la réception fonctionne). À renseigner dans le portail.
- `mqtt_topic` doit être **différent** de `hostname` (sinon le device recevrait ses propres publications, puisqu'il est abonné à `hostname/#`).

## Champs communs (publication)

Tout message publié contient, ajoutés automatiquement :

| Champ | Type | Valeur |
|---|---|---|
| `action` | string | type du message (voir ci-dessous) |
| `name` | string | `<hostname>` du device émetteur |

---

## 📤 Messages PUBLIÉS

### `power` — état marche/arrêt
Émis à chaque changement marche/arrêt (bouton PWR : extinction/rallumage, et au réveil du mode basse consommation).

| Champ | Type | Description |
|---|---|---|
| `state` | bool | `true` = allumé, `false` = éteint |

```json
{"action":"power","name":"warm_test","state":true}
```

### `temp` — consigne modifiée
Émis à chaque pas inc/dec et à chaque bascule du mode éco.

| Champ | Type | Description |
|---|---|---|
| `eco` | bool | mode éco actif |
| `order` | double | consigne **active** (éco si mode éco, sinon normale) |

```json
{"action":"temp","name":"warm_test","eco":false,"order":19.25}
```

### `meas` — température mesurée
Émis après stabilisation d'une nouvelle mesure (≈ `STAB_TEMP_PERIOD_MS` après un changement de valeur).

| Champ | Type | Description |
|---|---|---|
| `measure` | double | température mesurée (°C) |

```json
{"action":"meas","name":"warm_test","measure":18.80}
```

### `info` — instantané complet
Émis **en réponse à la commande reçue `info`**.

| Champ | Type | Description |
|---|---|---|
| `version` | string | version du firmware |
| `eco` | bool | mode éco actif |
| `order` | double | consigne **normale** |
| `order_eco` | double | consigne **éco** |

```json
{"action":"info","name":"warm_test","version":"V0.1.0","eco":false,"order":19.0,"order_eco":17.0}
```

### `error` — état du capteur de température
Émis **une seule fois par transition** d'état d'erreur du capteur.

| Champ | Type | Description |
|---|---|---|
| `error` | bool | `true` = capteur en erreur (≈ 1 h de lectures invalides), `false` = capteur rétabli |

```json
{"action":"error","name":"warm_test","error":true}
```

### `heat` — état du relais de chauffe
Émis à **chaque changement d'état** du relais (transition ON/OFF uniquement).

| Champ | Type | Description |
|---|---|---|
| `heat` | bool | `true` = chauffe active, `false` = chauffe coupée |

```json
{"action":"heat","name":"warm_test","heat":true}
```

---

## 📥 Messages REÇUS (commandes)

Publiés vers `<hostname>/#`. Le payload **doit** contenir le champ `command`.

### `power` — allumer / éteindre

| Champ | Type | Description |
|---|---|---|
| `command` | string | `"power"` |
| `state` | string | `"false"` ou `"0"` → éteint ; toute autre valeur → allumé |

```json
{"command":"power","state":"false"}
```

### `temp` — régler la consigne

| Champ | Type | Description |
|---|---|---|
| `command` | string | `"temp"` |
| `eco` | string | `"false"` ou `"0"` → mode éco off ; sinon on |
| `order` | string | nouvelle consigne (convertie en double) |

`eco` **et** `order` sont requis. La consigne s'applique à la consigne active selon le mode éco choisi.

```json
{"command":"temp","eco":"0","order":"20.5"}
```

### `info` — demander un instantané
Provoque l'émission du message publié `info` (voir ci-dessus).

```json
{"command":"info"}
```

### `reboot` — redémarrer
Redémarre l'ESP32 (après ~2 s).

```json
{"command":"reboot"}
```

### Messages ignorés
Tout message sans `command`, avec une commande inconnue, ou dont les champs requis manquent, est **ignoré** (simple trace série).

---

## Notes d'implémentation

- Côté **réception**, `state`/`eco` sont des **chaînes** comparées (en minuscules) à `"false"`/`"0"`. Côté **publication**, `state`/`eco`/`error`/`heat` sont des **booléens JSON** natifs.
- En **mode éco**, le `order` du message `temp` (consigne active) vaut la consigne éco ; le message `info` distingue toujours `order` (normale) et `order_eco` (éco).
- Le device ne publie que si la connexion au broker est établie **et** `mqtt_topic` non vide.
