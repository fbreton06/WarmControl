# Serveur Warm Control — tableau de bord web

Module Python du serveur domotique (Raspberry Pi `garage`) qui découvre les radiateurs sur MQTT, garde leur état et leur historique, et sert un tableau de bord web comparable à l'appli `warm_ctrl_app`, avec en plus les courbes dans le temps.

| Fichier | Rôle |
|---|---|
| `warm.py` | `Warm` (découverte, état, historique SQLite, commandes, programmation) et `WebServer` (page, API JSON, flux temps réel) |
| `warm_schedule.py` | programme hebdomadaire du mode éco et absences : fonctions pures (heure locale Europe/Paris, changements d'heure) |
| `warm_dashboard.html` | le tableau de bord : une seule page, sans dépendance externe |
| `simulate.py` | test local sans MQTT ni radiateur : 3 radiateurs simulés + 7 jours d'historique synthétique |
| `test_warm.py` | tests du programme et des absences, avec horloge simulée et radiateurs émulés comme le firmware |

Uniquement la bibliothèque standard de Python (3.11 sur le Pi) : rien à installer.

## Fonctionnement

Protocole : voir [`esp32/WarmCtrl/MQTT.md`](../esp32/WarmCtrl/MQTT.md). Le serveur est abonné à `warm/#` et parle en tant que `warm/server`.

- **Découverte** : tout message publié par un radiateur (événement sous `warm/server/<nom>`, réponse à l'appli sous `warm/app/<commande>`) l'ajoute à la liste, avec pour identifiant son topic (`source`). Le serveur lui demande alors son état complet (`info`). Les anciens messages retained `<topic>/<hostname>/state` (firmwares antérieurs) servent d'indice : le serveur pingue ce topic pour trouver un radiateur qui ne publie rien.
- **Redémarrage d'un module** (événement `online`) : sa mesure devient inconnue jusqu'au premier événement `meas`. Avant sa première lecture, le firmware annonce `"measure": 0` dans son état complet (réponse à `info`, de l'appli comme du serveur) ; ce 0 n'est donc pas repris.
- **Joignabilité** : `ping` toutes les 60 s. Sans message depuis 130 s, le radiateur passe hors ligne et ses courbes s'interrompent.
- **Commandes** : `power`, `temp` et `orders`, avec les mêmes règles que l'appli (consignes bornées à 5…45 °C, éco ≤ normale).
- **Nom affiché** : par défaut le dernier niveau du topic (`warm/salon` → « Salon »), modifiable depuis la page.

## Programme hebdomadaire et absences

Les radiateurs n'ont pas d'horloge : c'est le serveur qui envoie les commandes au bon moment (à chaque `run()`, toutes les 30 s, et aussitôt après un changement de réglage). Si le Pi est arrêté, les radiateurs gardent simplement leur dernier état.

**Programme** (un par radiateur, « Copier vers… » d'un jour à d'autres et d'un radiateur à d'autres) : des plages **éco** par jour de la semaine, au quart d'heure, qui peuvent passer minuit (22:00 → 06:30) ; mode normal en dehors. Seul le mode éco est programmé, jamais les consignes ni la marche/arrêt.

- Appliqué **aux bascules** seulement (changement de mode), pas en continu : un changement fait à la main (boutons, appli, tableau de bord) dure jusqu'à la bascule suivante ; la carte affiche « Dérogation · reprise à … » et la page du radiateur un bouton **Reprendre**. Enregistrer un programme applique aussitôt son mode courant.
- Heure locale Europe/Paris : une bascule dans l'heure qui n'existe pas (dernier dimanche de mars, 02:00–03:00) a lieu à 03:00 ; une bascule dans l'heure répétée (dernier dimanche d'octobre) a lieu une seule fois, la première.
- Rattrapage : radiateur injoignable ou serveur arrêté à l'heure d'une bascule → la dernière bascule manquée est appliquée dès que possible.

**Absence** (page « Absence », bouton valise de l'en-tête) : départ maintenant ou plus tard, retour, relance 6/12/24/36 h avant le retour (12 h par défaut), radiateurs concernés (tous sauf « Test » par défaut). Une seule absence à la fois.

| Étape | Hors-gel (par défaut) | Arrêt complet |
|---|---|---|
| départ | chaque radiateur choisi, même éteint, passe allumé en éco à la consigne hors-gel (8 °C par défaut, 5…12) | les radiateurs allumés passent en éco puis s'éteignent (l'extinction enregistre le mode en NVS) ; les éteints ne sont pas touchés |
| retour − relance | consignes d'avant le départ rétablies, en éco ; ceux éteints au départ sont rééteints | les radiateurs allumés au départ sont rallumés en éco |
| retour | chaque radiateur allumé au départ reprend son programme, ou à défaut son mode d'avant le départ | idem |

- L'état d'avant le départ (marche, mode, consignes) est photographié au premier contact, enregistré **avant** toute commande, et survit à un redémarrage.
- Les changements faits à la main pendant l'absence sont respectés : le serveur n'agit qu'aux étapes. « Je rentre maintenant » enchaîne relance et retour ; repousser le retour pendant la relance remet le hors-gel.
- Un radiateur injoignable pendant toute l'absence n'a rien à rétablir. Un radiateur parti hors ligne avant d'être rétabli l'est à son retour (l'absence reste affichée jusqu'à 7 jours), ou rejoint l'absence suivante avec son état d'origine.
- Sans mesure quand un radiateur est éteint (firmware), seul le hors-gel permet de suivre les températures pendant l'absence.

**Commandes** : `temp` (mode éco ; avec la consigne du mode choisi telle que connue pour un firmware antérieur à V3.0.5, sans consigne à partir de V3.0.5), `orders`, `power` ; allumage en premier, extinction en dernier. Avant V3.0.5, un radiateur à laisser éteint dont les réglages changent est brièvement rallumé pour que l'extinction les enregistre en NVS ; plus nécessaire en V3.0.5 (le serveur lit la version dans l'état du radiateur). Elles portent un `id` `plan-<n>` : leurs réponses se distinguent des changements manuels. Le serveur n'envoie rien tant qu'il n'a pas l'état complet et récent du radiateur (réponse à `info` après sa reconnexion), pour ne pas défaire un réglage fait entre-temps en Bluetooth. Sans le résultat attendu, nouvel essai toutes les 60 s, 5 fois au plus, puis le message « Programmation : le radiateur n'a pas suivi ». Rien n'est appliqué avant la synchronisation NTP de l'horloge (Pi sans RTC), ou 10 min après le démarrage au plus tard.

## Stockage (`warm.db`, SQLite)

| Table | Contenu |
|---|---|
| `devices` | un radiateur par topic : nom d'hôte, nom affiché, dernier état connu, première et dernière apparition |
| `history` | une ligne à chaque changement de `measure`, `order`, `order_eco`, `eco`, `power` ou `error` ; ligne vide = état inconnu (hors ligne, serveur arrêté) |
| `heat` | taux de chauffe par tranche de 5 min (0…1), tranches à 0 omises |
| `settings` | réglages en JSON : `schedules` (programme par radiateur), `marks` (dernière bascule appliquée par radiateur), `vacation` (absence, état avant départ et étapes faites) ; écrits aussitôt |

La chauffe n'est pas stockée en événements : la régulation PID du firmware fait basculer le relais toutes les 5 s (`REGUL_PERIOD_MS`), soit des dizaines de milliers d'événements `heat` par jour et par radiateur.

Écritures groupées (validation toutes les 30 s au plus), historique conservé 400 jours.

## API

| Requête | Réponse |
|---|---|
| `GET /` | le tableau de bord |
| `GET /api/devices` | `{"devices":[…]}` : `source`, `name`, `label`, `online`, `last_seen`, `ok`, `message`, `state` (dernier état complet) |
| `GET /api/history?source=warm/salon&hours=24` | `columns`, `rows` (changements, précédés du dernier état avant la période), `heat` (`[ts, taux]`), `heat_bucket` |
| `GET /api/events` | Server-Sent Events : `event: devices` (liste complète) à la connexion, puis un radiateur à chaque changement |
| `POST /api/command` | `{"source":"warm/salon","command":"orders","order":20,"order_eco":17}` ; aussi `power` (`state`), `temp` (`eco`, `order`), `info`, `ping` |
| `POST /api/label` | `{"source":"warm/salon","label":"Salon"}` |
| `GET /api/plan` | `schedules`, `vacation` (avec `phase` : `null` prévue, `away`, `preheat`, `back`, et `preheat_at`), `limits` |
| `POST /api/schedule` | `{"schedules":{"warm/salon":{"enabled":true,"days":[[[1320,1830]],[],…7 jours]}}}` : plages `[début, fin]` en minutes depuis minuit, `0 ≤ début < 1440`, `début < fin ≤ début + 1440` |
| `POST /api/schedule/resume` | `{"source":"warm/salon"}` : fin de la dérogation, retour au mode du programme |
| `POST /api/vacation` | `{"action":"set","start":…,"end":…,"preheat_h":12,"mode":"frost","frost":8,"sources":[…]}` (horodatages Unix) ; `{"action":"edit","end":…,"preheat_h":…}` (absence en cours) ; `{"action":"back"}` ; `{"action":"cancel"}` (absence prévue) |

L'appli mobile `warm_ctrl_app` (à partir de V3.1.0) utilise la même API : réglage « Serveur domotique » (`http://10.11.0.6:8080`), flux `/api/events`, puis `/api/schedule`, `/api/schedule/resume` et `/api/vacation`. Ses requêtes annoncent leur `Content-Length` : le serveur ne lit pas les envois par morceaux.

Chaque vue de radiateur (`/api/devices`, flux) porte aussi `plan` : `scheduled`, `eco` (mode du programme), `next` (`[horodatage, éco]` de la prochaine bascule), `override`, `pending`, `vacation` (étape en cours). Le flux envoie aussi `event: plan` (réglages complets) à la connexion et à chaque changement.

Les `POST` n'acceptent que `Content-Type: application/json` : une page d'un autre site ne peut pas les envoyer depuis le navigateur sans requête préalable CORS, que le serveur ne satisfait pas. **Pas d'authentification** : réservé au réseau local.

## Intégration dans `garage.py`

```python
from warm import Warm, WebServer, WARM_TOPICS

warm = Warm(os.path.join(HOME, "warm.db"), mqtt.json_publish, trace)       # publish(topic, dict)
mqtt.subscribe_topic(WARM_TOPICS, warm.on_message, warm.on_connect)        # on_message(topic, payload bytes)
web = WebServer(warm, 8080, os.path.join(HOME, "warm_dashboard.html"), trace)
# boucle principale, toutes les 30 s : warm.run()
# arrêt : web.close(), puis MQTT, puis warm.close()
```

`trace` doit fournir `info`, `warning` et `exception`. La page est relue à chaque requête : la modifier ne demande pas de redémarrer le service.

## Déploiement

```bash
scp warm.py warm_schedule.py warm_dashboard.html garage:
```

```bash
ssh garage 'systemctl --user restart garage'
```

Tableau de bord : http://garage.local:8080 (le port 8000 est déjà pris sur le Pi).

## Test local

```bash
python3 simulate.py
```

Puis http://localhost:8765/. Les commandes de la page sont exécutées par les radiateurs simulés (une à une, dans l'ordre, comme le firmware). Le programme et l'absence y suivent l'horloge réelle.

```bash
python3 -m unittest test_warm -v
```

Scénarios en accéléré (horloge simulée) : bascules, dérogation, radiateur injoignable à l'heure d'une bascule, redémarrage du serveur, changements d'heure, absences hors-gel et arrêt, retour avancé ou repoussé.
