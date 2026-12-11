# LidarPlan — métré LiDAR à l'iPhone (bêta 0.2)

App iPhone qui scanne au LiDAR un sol, une fouille ou une pièce et en fait **un plan à l'échelle** :
au lieu de garder des millions de points, chaque case de **10 cm** (ou 7 / 5 cm) garde le nombre de
points et leur **position moyenne exacte**. Le fichier reste léger (1,6 Mo pour la fouille simulée) et les hauteurs restent
précises au centimètre, même en maille de 10 cm. Le plan se dessine **en direct** pendant le scan.

```
iPhone (scan + mini-carte + tapis AR)  →  .zip (AirDrop)  →  ordinateur  →  visionneuse (page web)
                                                                                 (mesures, coupe, gravier, 3D)
```

## Ce que fait la bêta

| Sur l'iPhone | Sur l'ordinateur (visionneuse, `viewer/index.html`) |
|---|---|
| Liste des enregistrements, export .zip, renommer, supprimer | Plan vu de dessus coloré par hauteur, quadrillé au mètre, redressable |
| Nouveau scan : maille 10 / 7 / 5 cm, confiance, portée | Mesure à plat entre deux points (accroche la face réelle des murs) |
| Mini-carte en direct (case = pixel, couleur = hauteur, gris = murs) | Coupe du sol entre deux points, avec le niveau cible |
| Tapis coloré en réalité augmentée sur les zones déjà captées | « Poser le 0 » sur un repère (bord du trou, seuil) |
| Visée au centre de l'écran : hauteur par rapport au « 0 » (comme un niveau laser) | Gravier : volume jusqu'au niveau cible, marge, tonnage, « à creuser » |
| **Départ au point 0** : on vise le 0 (niveau fini) à 30–60 cm, il se prend tout seul en 1 s | Le point 0 de l'app est dessiné sur le plan |
| Repère rouge du 0 en AR ; contrôle de dérive en le revisant à la fin | Redressement automatique sur les murs |
| Bouton « 0 ici », pause, maillage ARKit en option | Zone auto (sol sous un seuil), rectangle dessiné ou tout le relevé |
| Fichiers : scan.json, points.ply, mesh.obj (murs/portes/fenêtres), floor.csv, preview.png | Vue 3D des cases et du trajet de l'iPhone |

Démo de la visionneuse : `samples/viewer-demo/` (fouille simulée 3,30 × 6,00 m) — servir le dossier
(`python3 -m http.server` dedans) puis ouvrir http://localhost:8000.

## Vérifié avant livraison (sans iPhone)

- **Compilation dans Xcode 16.4** (SDK iOS 18.5) pour iPhone et pour le simulateur : 0 erreur, 0 avertissement.
  L'app tourne dans le simulateur iPhone 16 Pro (liste, lecture des scans ; le scan lui-même exige un vrai LiDAR).
- **Banc « grande pièce »** (`ios/Bench/main.swift`) : pièce de 10 × 8 m, murs de 2,5 m, porte, fenêtre, fouille de
  6,00 × 3,30 × 1,15 m au milieu, maille 5 cm, 5 329 images (4,4 min de scan), sur Mac M2 Pro :
  - point 0 pris en 1,0 s à 0,9 mm près ;
  - intégration 0,54 ms par image (budget 50 ms) ; mise à jour de la carte 1,8 ms (analyse complète : 5,4 ms) ;
  - tapis AR : seulement ~4 100 tuiles régénérées par mise à jour au lieu de 26 700 ;
  - mémoire de la grille +21 Mo ; enregistrement 0,3 s (scan.json 10,7 Mo, points.ply 4,3 Mo) ;
  - pièce mesurée **10,000 × 8,000 m**, fouille **5,992 × 3,289 m**, sols à 1,1–1,8 mm (95 % des cases).
- **Moteur testé sur une fouille simulée** (trou 3,30 × 6,00 m, profondeur 1,15 m, fond en pente, bosse de 10 cm,
  bruit LiDAR réaliste, 258 images) : `ios/Tests/main.swift`.
  - fond retrouvé à **1,6 mm** près (95 % des cases), terrain à 1,2 mm ;
  - trou mesuré entre parois **3,300 × 5,993 m** ;
  - gravier jusqu'à −1,05 m : moteur **1,96 m³**, visionneuse **1,87 m³ net** (vrai 1,92) ; à creuser 0,054 m³ (vrai 0,051) ;
  - 0,4 ms par image sur le Mac ; rafraîchissement de 335 000 colonnes en 56 ms.
- **Relecture adversariale** du code iOS : tous les points relevés corrigés (enregistrement atomique et réessai,
  tapis AR à grande échelle, compteurs exacts, double démarrage, reprise après interruption, alerte de chauffe).

⚠ Ces chiffres viennent d'une **simulation à pose parfaite**. Sur le terrain, l'erreur dominante sera la dérive
du suivi de l'iPhone sur la distance parcourue : c'est ce que le premier test réel doit mesurer.

## Installer l'app sur l'iPhone

Il faut un iPhone **Pro** (12 Pro ou plus récent : LiDAR). Sur le Mac : Xcode 16.4 installé, Apple ID ajouté
dans Xcode (équipe personnelle déjà réglée dans le projet).

1. Brancher l'iPhone au câble, le déverrouiller, « Faire confiance à cet ordinateur ».
2. Sur l'iPhone : Réglages › Confidentialité et sécurité › **Mode développeur** → activer (l'iPhone redémarre).
3. Sur le Mac, dans le Terminal : `bash ~/LidarPlan/installer-iphone.sh`
   (compile, signe, installe et lance). Autre voie : ouvrir `~/LidarPlan/LidarPlan.xcodeproj`, choisir l'iPhone
   en haut de la fenêtre, puis **▶**.
4. Premier lancement : si iOS refuse d'ouvrir l'app, Réglages › Général › VPN et gestion de l'appareil ›
   ton Apple ID › Faire confiance.

Avec un Apple ID gratuit, l'app reste valable **7 jours** : il suffit de relancer ▶ (ou le script) pour la renouveler.

**Première installation** (testée sur iPhone 15 Pro Max sous iOS 27.2.1 avec Xcode 16.4 : ça marche). Il faut :
- créer `ios/Config/Local.xcconfig` contenant `DEVELOPMENT_TEAM = TON_ID` (Xcode › Réglages › Comptes) ;
- activer le Mode développeur sur l'iPhone (il n'apparaît qu'une fois l'iPhone branché au Mac avec Xcode) ;
- se reconnecter à l'Apple ID dans Xcode › Réglages › Comptes (session expirée) ;
- accepter le nouveau contrat de licence sur developer.apple.com/account ;
- créer le certificat **dans Xcode, pas à distance** : Réglages › Comptes › Gérer les certificats › « + » › Apple Development
  (lancé par SSH, Xcode crée le certificat chez Apple mais ne peut pas ranger sa clé dans le trousseau : certificat
  « Missing Private Key » inutilisable, qu'on peut ignorer) ;
- « Register Device » au premier ▶ dans Xcode.
Ensuite, ▶ ou le script suffisent.

## Premier test réel : une petite pièce (≈ 15 min)

But : mesurer l'écart entre l'app et le mètre ruban, avant de passer à la fouille.

1. **Au mètre ruban**, noter : longueur et largeur de la pièce (mur à mur, à 1 m du sol), largeur d'une porte,
   hauteur d'une table ou d'un plan de travail.
2. Marquer le point 0 (croix au crayon sur le seuil de la porte, ou au sol fini).
3. App › **+** › nom « Pièce test 10 cm », maille **10 cm**, « Départ au point 0 » activé › Démarrer.
   Tenir l'iPhone à 30–60 cm au-dessus de la croix, la croix de l'écran dessus, sans bouger : le 0 se prend
   tout seul en une seconde (vibration), le scan démarre.
4. Marcher **lentement** le long des murs, l'iPhone vers le sol à ~45°, couvrir tout le sol (la mini-carte
   se remplit), puis balayer les murs jusqu'à ~1,5 m, portes et fenêtres comprises.
5. **Revenir au point 0** à la fin et le viser à nouveau : l'app affiche « Contrôle du 0 : écart … mm » = la dérive
   verticale accumulée (enregistrée dans le scan). Vérifier aussi que les murs ne se « dédoublent » pas.
6. Viser le dessus de la table : l'app affiche sa hauteur par rapport au 0 → noter.
7. **Terminer**, puis dans le détail : Exporter (.zip) › AirDrop › le Mac.
8. Refaire le même scan en maille **5 cm**.
9. Sur l'ordinateur : `python3 tools/lidarplan_pack.py lidarplan-….zip` range le scan avec sa visionneuse
   (dans `~/lidarplan-scans/`, ou `--out`) et affiche le résumé chiffré ; ouvrir ensuite le dossier produit
   avec `python3 -m http.server`. `--from-mac` va chercher le dernier zip sur un Mac par SSH (`LIDARPLAN_MAC_SSH`).

**Critères de réussite de la bêta** : dimensions de la pièce à ±2 cm, hauteur de la table à ±1 cm,
sol d'une pièce plate lu à ±5 mm, contrôle du 0 à ±1 cm, aucun mur dédoublé au retour au point de départ.

## Pour la fouille de la piscine (≈ 80 m² avec les abords, murs jusqu'à 2 m)

- Départ au **0** sur le niveau fini ou un repère fixe qui ne bougera pas (piquet, seuil), marqué pour le reviser.
- Maille 5 cm possible : le banc 80 m² montre que l'iPhone a une large marge de calcul.
- Faire des boucles qui repassent par des zones déjà vues (ARKit corrige alors sa dérive), finir sur le 0.
- Faire le tour du trou à ~1 m du bord, iPhone vers le fond, puis descendre dedans et balayer le fond par bandes.
- Dans la visionneuse : zone « Sol sous un seuil » (le trou se sélectionne tout seul), niveau cible = dessus du
  gravier par rapport au 0 (ex. −1,05 m), densité du gravier, marge → volume et tonnage.
- Éviter le plein soleil direct sur le fond (portée LiDAR réduite) et les flaques (pas de mesure sur l'eau).

## Limites connues (bêta)

- **Dérive** : sur un long parcours, le suivi de l'iPhone dérive (des développeurs signalent une dérive accrue
  sous iOS 26.4+ sur les iPhone à LiDAR — non vérifié). Scans courts (< 10 min), retour au point de départ.
- **Chaque scan a son propre repère** : on ne fusionne pas encore deux scans.
- Les cases à cheval sur une paroi comptent pour moitié dans les volumes ; les cases douteuses (sol à plus de
  15 cm de la médiane de ses voisines) sont écartées et signalées.
- La vue 3D montre les cases (nuage), pas un maillage ; le maillage ARKit est dans `mesh.obj`
  (groupes : mur, sol, plafond, table, siege, fenetre, porte, autre).

## Arborescence

```
ios/LidarPlan.xcodeproj         projet Xcode (dossier synchronisé : tout fichier ajouté dans ios/LidarPlan est compilé)
ios/LidarPlan/Core/             moteur sans ARKit (grille, projection, export, rendu du plan) — testable sur Mac
ios/LidarPlan/Scan/             ARKit / RealityKit : session de scan, tapis AR, écran de scan
ios/LidarPlan/Library/          liste, détail, export zip
ios/Tests/main.swift            test sur fouille simulée :  swiftc -O LidarPlan/Core/*.swift Tests/main.swift -o /tmp/t && /tmp/t
ios/Tests/typecheck.sh          compilation complète sans Xcode (SDK iOS des Command Line Tools)
ios/Bench/main.swift            banc 80 m² (performances + justesse) : swiftc -O LidarPlan/Core/*.swift Bench/main.swift -o /tmp/b && /tmp/b
ios/installer-iphone.sh         compile, signe et installe sur l'iPhone branché (à lancer dans le Terminal du Mac)
viewer/index.html               visionneuse (artefact) : charge scan.json posé à côté, ou un .zip
tools/lidarplan_pack.py         range un scan avec sa visionneuse + résumé chiffré (Python standard)
samples/                        fouille simulée et démo de la visionneuse
```

## Format `scan.json` (version 1)

Unités : **millimètres entiers**. Repère ARKit : `y` vertical vers le haut (gravité), `x` et `z` horizontaux,
origine = position de l'iPhone au début du scan.

- `meta` : nom, date, maille (`grid.cellSize`, `grid.layerHeight` en m), réglages, compteurs, et pour le 0 :
  `referenceY` (m), `referencePoint` [x, y, z] (m), `referenceMode` (`depart` ou `visee`), `referenceSpread`
  (dispersion des mesures du 0, m), `closureDY` / `closureDH` (contrôle de dérive en fin de scan, m).
- `voxels` : `[i, tranche, k, nb_points, x, y, z]` — une entrée par case de 10 × 2 × 10 cm ayant ≥ 2 points ;
  `x, y, z` = barycentre exact des points.
- `floor` : `[i, k, x, z, floor_y, count, wall, top_y, structure, wall_x, wall_z]` — une entrée par case du plan :
  hauteur du sol, mur oui/non, haut de structure, position réelle de la face du mur.
- `trajectory` : `[t_ms, x, y, z]` — trajet de l'iPhone toutes les 0,2 s.
