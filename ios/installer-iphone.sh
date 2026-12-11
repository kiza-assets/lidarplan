#!/bin/bash
# Installe LidarPlan sur l'iPhone branché au Mac.
# Avant : iPhone branché au câble, déverrouillé, « Faire confiance à cet ordinateur »,
#         Réglages › Confidentialité et sécurité › Mode développeur activé.
# Lancer depuis le Terminal du Mac, à la racine du dépôt :  bash ios/installer-iphone.sh
# (pas par SSH la première fois : la création du certificat a besoin du trousseau de la session ouverte)
set -uo pipefail
cd "$(dirname "$0")"
TEAM=${TEAM:-$(sed -n "s/^DEVELOPMENT_TEAM *= *//p" Config/Local.xcconfig 2>/dev/null | tr -d " ")}
if [ -z "$TEAM" ]; then
  echo "Identifiant d'équipe Apple inconnu : crée Config/Local.xcconfig avec « DEVELOPMENT_TEAM = TON_ID »"
  echo "(Xcode › Réglages › Comptes), ou lance :  TEAM=TON_ID bash installer-iphone.sh"
  exit 1
fi
BUNDLE=com.aracgroupe.lidarplan
DD=/tmp/lidarplan-dd-device
LOG=/tmp/lidarplan-install.log
JSON=$(mktemp)

xcrun devicectl list devices --json-output "$JSON" >/dev/null 2>&1
read -r UDID NAME OSV <<<"$(python3 - "$JSON" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
for dev in d.get("result", {}).get("devices", []):
    hp, cp, dp = dev.get("hardwareProperties", {}), dev.get("connectionProperties", {}), dev.get("deviceProperties", {})
    if hp.get("deviceType") == "iPhone" and cp.get("tunnelState") != "unavailable":
        print(hp.get("udid", ""), dp.get("name", "iPhone").replace(" ", "_"), dp.get("osVersionNumber", "?"))
        break
PY
)"
if [ -z "${UDID:-}" ]; then
  echo "Aucun iPhone branché et disponible. Branche-le, déverrouille-le, accepte « Faire confiance », puis relance."
  exit 1
fi
echo "iPhone trouvé : ${NAME//_/ } (iOS $OSV)"

echo "Compilation et signature (équipe $TEAM)…"
if ! xcodebuild -project LidarPlan.xcodeproj -scheme LidarPlan -configuration Debug \
     -destination "id=$UDID" -derivedDataPath "$DD" \
     -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
     DEVELOPMENT_TEAM="$TEAM" build >"$LOG" 2>&1; then
  echo "Échec de la compilation ou de la signature. Lignes utiles :"
  grep -E "error:|requires|not supported|provisioning|Signing" "$LOG" | sort -u | head -15
  echo "Journal complet : $LOG"
  exit 2
fi

APP="$DD/Build/Products/Debug-iphoneos/LidarPlan.app"
echo "Installation sur l'iPhone…"
xcrun devicectl device install app --device "$UDID" "$APP" || exit 3
echo "Lancement…"
if ! OUT=$(xcrun devicectl device process launch --device "$UDID" "$BUNDLE" 2>&1); then
  if echo "$OUT" | grep -q "Locked"; then
    echo "Installée. L'iPhone était verrouillé : déverrouille-le et ouvre LidarPlan depuis l'écran d'accueil."
  else
    echo "$OUT" | tail -3
    echo "Installée, mais iOS bloque le lancement : sur l'iPhone, Réglages › Général › VPN et gestion de l'appareil"
    echo "› ton Apple ID › Faire confiance, puis ouvre LidarPlan depuis l'écran d'accueil."
  fi
fi
echo "Terminé."
