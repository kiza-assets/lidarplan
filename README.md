# LidarPlan — métré LiDAR à l'iPhone (bêta 0.4)

App iPhone qui scanne au LiDAR un sol, une fouille ou une pièce et en fait **un plan à l'échelle** :
au lieu de garder des millions de points, chaque case de **10 cm** (ou 7 / 5 cm) garde le nombre de
points et leur **position moyenne exacte**. Le fichier reste léger (`scan.json` : 1,0 Mo pour la fouille simulée en maille 10 cm, 0,9 Mo pour une
salle de bain réelle en maille 5 cm) et les hauteurs restent
précises au centimètre, même en maille de 10 cm. Le plan se dessine **en direct** pendant le scan.
Depuis la 0.3, les **murs et les parois de la fouille** (surfaces raides) sont aussi gardés dans une grille fine
de **2 cm**, avec leur orientation, pour analyser leur vraie forme : une paroi creusée dans la terre n'est jamais
droite (biseau, bosses), et l'app ne la suppose pas plane.
Depuis la 0.4, on peut **viser des piquets** pendant le scan. Leurs distances mesurées au ruban servent de
**contrôle** du plan, paire par paire, et la visionneuse affiche la dérive réellement observée. Le plan n'est
**pas recalé** dessus (voir « Piquets (0.4) »).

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
| **0.3** : murs et parois captés en cases de 2 cm ; **tapis bleu sur les murs** en AR (clair = à repasser) ; surface de murs captée | **0.3** : voir « Murs et parois (0.3) » ci-dessous |
| **0.3** : en appuyant sur « Terminer », rappel de reviser le 0 pour mesurer la dérive ; alerte si elle dépasse 1 cm | |
| **0.4** : bouton « Piquet » : viser la tête de chaque piquet (A, B, C…) ; hauteur lue par rapport au 0 ; « Revoir le piquet A » mesure la dérive | **0.4** : carte « Piquets » (ruban contre LiDAR, dérive observée), ouvertures lues dans `plan.json`, volume de gravier en fourchette — voir « Piquets (0.4) » |

Démo de la visionneuse : `samples/viewer-demo/` (fouille simulée 3,30 × 6,00 m) — servir le dossier
(`python3 -m http.server` dedans) puis ouvrir http://localhost:8000.

## Premier essai réel (11/12/2026, iPhone 15 Pro Max, iOS 27.2.1)

- **Bêta 0.2 : la caméra restait figée et le scan ne démarrait pas.** À l'ouverture de l'écran de scan (présenté
  en plein écran), SwiftUI appelle `onDisappear` juste après `onAppear` : le journal de la 0.2.1 montre l'arrêt 4 ms
  après l'affichage. En 0.2, `onDisappear` mettait la session ARKit en pause et rien ne la relançait. **Corrigé en
  0.2.1** : la session est relancée si l'écran réapparaît (journal : première image 0,5 s après le lancement).
- Scan d'une salle de bain en maille 5 cm, 58 s : 60 images/s reçues, ~17,5 images/s intégrées (plafond : 20), rendu à 60 i/s,
  point 0 pris tout seul (dispersion 4,3 mm), 6,6 m² de sol, `scan.json` de 0,9 Mo.
- **Contrôle du 0 (dernière visée du 0 à moins de 5 cm, après 20 s de scan) : 2,8 cm d'écart vertical**, au-delà
  de l'objectif de ±1 cm. Hypothèse non mesurée : une salle de bain (miroir, carrelage clair, petite surface) est
  un cas difficile pour le suivi ARKit. À refaire dans une pièce
  ordinaire et à comparer au mètre ruban.

**Diagnostic** : pendant le scan, une ligne grise « Diag » affiche les images reçues par seconde, le rendu, la
profondeur LiDAR, l'état du suivi et le nombre d'images intégrées. Le même journal est écrit dans
`Documents/diagnostic.txt` (app Fichiers › Sur mon iPhone › LidarPlan).

## Vérifié avant livraison (sans iPhone)

- **Compilation dans Xcode 16.4** (SDK iOS 18.5) pour iPhone : 0 erreur, 0 avertissement (hors message de
  l'outil Apple `appintentsmetadataprocessor`). Compilation pour le simulateur iPhone 16 Pro réussie ; l'app y
  tourne (liste, lecture des scans ; le scan lui-même exige un vrai LiDAR).
- **Banc « grande pièce »** (`ios/Bench/main.swift`) : pièce de 10 × 8 m, murs de 2,5 m, porte, fenêtre, fouille de
  6,00 × 3,30 × 1,15 m au milieu, maille 5 cm, 5 329 images (4,4 min de scan), sur Mac M2 Pro :
  - point 0 pris en 1,0 s à 0,9 mm près ;
  - intégration 0,71 ms par image avec la grille des murs (0.3, budget 50 ms ; 0,54 ms sans les murs en 0.2) ;
    analyse incrémentale de la grille 1,8 ms (complète : 5,4 ms), image de la mini-carte 0,2 ms (mesures 0.2) ;
  - tapis AR : seulement ~4 100 tuiles régénérées par mise à jour au lieu de 26 700 ;
  - mémoire +73 Mo avec les murs (0.3 ; +21 Mo sans en 0.2) ; enregistrement 0,5 s (scan.json 23 Mo avec les murs,
    10,7 Mo sans ; points.ply 4,3 Mo) ;
  - pièce mesurée **10,000 × 8,000 m**, fouille **5,992 × 3,289 m**, sols à 1,1–1,8 mm (95 % des cases).
- **Moteur testé sur une fouille simulée** (trou 3,30 × 6,00 m, profondeur 1,15 m, fond en pente, bosse de 10 cm,
  bruit LiDAR réaliste, 258 images) : `ios/Tests/main.swift`.
  - maille 10 cm : fond retrouvé à **1,6 mm** près (95 % des cases) ; trou mesuré entre parois **3,300 × 5,993 m** ;
    gravier jusqu'à −1,05 m **1,96 m³**, à creuser 0,084 m³ ;
  - maille 5 cm : fond à 2,5 mm ; trou 3,300 × 5,994 m ; gravier 1,94 m³, à creuser 0,066 m³ ;
  - valeurs vraies : gravier 1,92 m³, à creuser 0,051 m³. `tools/lidarplan_pack.py` (zone sous −0,60 m) donne
    1,87 m³ net et 0,054 m³ à creuser sur l'échantillon `samples/fouille-simulee-10cm`.

⚠ Ces chiffres viennent d'une **simulation à pose parfaite**. Sur le terrain, l'erreur dominante sera la dérive
du suivi de l'iPhone sur la distance parcourue : c'est ce que le premier test réel doit mesurer.

## Murs et parois (0.3)

Une paroi creusée dans la terre n'est jamais droite : biseau, bosses, éboulis. La 0.3 ne la suppose donc pas
plane. Elle garde la forme réelle et ne se sert d'une « paroi moyenne » que pour coter.

**Sur l'iPhone**
- Chaque point d'une surface raide (normale à moins de 30° de l'horizontale) va aussi dans une grille de
  **2 cm**, avec son orientation. L'orientation est calculée sur un pixel de profondeur sur quatre.
- Un **tapis bleu** se pose sur les murs déjà vus. Bleu clair : peu de points, à repasser. Bleu franc : bien vu.
- La surface de murs captée s'affiche à côté de celle du sol.
- En appuyant sur « Terminer » sans avoir revisé le 0, l'app propose de le viser d'abord : l'écart mesuré donne
  la dérive du scan. Au-delà de 1 cm, elle conseille une boucle par les zones déjà scannées.

**Dans la visionneuse**, carte « Fouille et parois » :
- Bouton **Courbes** : courbes de niveau de la fouille tous les 10 cm, comme une carte de relief. Serrées,
  la paroi est raide ; écartées, elle est en biseau.
- Tableau des **coupes horizontales** : largeur × longueur du trou à chaque profondeur, au cm près. Si un côté
  est trop peu couvert, la cote est marquée « non mesurable » plutôt qu'inventée.
- **Pente des parois** par côté : min / médiane / max en degrés depuis la verticale, et recul du haut vers le bas.
- **Plans moyens** de chaque mur et de chaque paroi : talus, et creux et bosses (p5 à p95 en cm).
- Bouton **Murs** : plans moyens sur le plan, avec les cotes intérieures.
- Une paroi **vue deux fois** à quelques cm d'écart (dérive du suivi) est signalée, jamais moyennée.
- La coupe de l'outil « Mesurer » montre tous les points de la paroi le long du trait, surplomb compris, en plus
  de la ligne du sol.
- **Précision** : cotes au cm avec « ± dérive mesurée » si le 0 a été revisé, sinon « précision non contrôlée :
  vérifier au mètre ruban ». Jamais de mm dans une cote.
- Exports **DXF** (R12, en mm, calques COURBES, MURS, COTES, ZERO) et **SVG au 1:50** avec cartouche.
- Analyse en 3,5 à 3,8 s pour un scan du banc de 80 m² (mesurée par `node tools/test_walls.mjs`).
- Testée par node sur une fouille synthétique en biseau de 20° avec ±3 cm de bosses : coupes à ±3 cm, pentes
  19,8–20,5°. Testée aussi sur les scans du banc : pièce 10,00 × 8,00 m, trou 6,00 × 3,30 m, et 6,01 × 3,30 m avec
  3 cm de dérive. La mise en page n'a pas été vérifiée dans un vrai navigateur.

Une paroi n'est gardée en cases de 2 cm que **vue à moins de 2,5 m**. Plus loin, elle reste mesurée par la
grille du sol (barycentre par couche de 2 cm), que la visionneuse utilise aussi. Pour avoir les parois de la
fouille en 2 cm, descendre dans le trou ou se pencher au bord : le tapis bleu montre ce qui est déjà pris.

**Vérifié sur le banc 80 m²** (Mac M2 Pro, simulation à pose parfaite sauf mention) :
- Murs en cases de 2 cm :
  - +73 Mo de mémoire pour tout le scan ; pic du processus 127 Mo, rendu simulé compris ;
  - `scan.json` 23 Mo ; enregistrement en 0,5 s ;
  - les murs ajoutent **+26 %** au temps d'intégration d'une image, mesuré sur les mêmes images avec et sans.
- 0,1 % des cases de mur sont du sol pris pour un mur ; 99,6 % des orientations sont justes.
- Paroi moyenne de chaque mur et de chaque paroi de la fouille à **0,1 mm** du vrai plan.
- Parois en biseau à 20°, 30° et 45° depuis la verticale : pente retrouvée à 0,1° près, avec le seuil livré.
  Le seuil de 30° s'applique point par point sur des normales bruitées (bruit simulé : 4 mm + 0,3 % de la
  distance) : c'est un tri statistique. Une paroi à 45° donne encore les trois quarts des cases d'une paroi
  verticale (59 000 contre 77 000 pour les 4 parois du trou), le sol presque rien. Sur l'iPhone, la part gardée
  dépendra du bruit réel du capteur (PROSPECTIF). Ce qui manque reste dans la grille du sol, que la visionneuse
  lit aussi.
- Terre bosselée de ±3 cm (avec biseau de 20°) : paroi moyenne à 1,5 mm près du vrai.
- **Avec 3 cm de dérive du suivi injectée**, les parois moyennes se décalent jusqu'à **22 mm**. C'est la vraie
  limite sur le terrain, d'où le contrôle du 0 et les cotes en « ± ».
- Cases de 1 cm essayées et écartées (+295 Mo, `scan.json` de 85 Mo, sans gain sur les parois moyennes), comme
  les cases de 5 cm (11 % de sol pris pour un mur) : essais pendant le développement, avant les derniers réglages,
  sorties non conservées.

PROSPECTIF : coût réel sur iPhone et justesse sur une vraie fouille à mesurer. La ligne « Diag » donne les images
intégrées par seconde. Comparer une cote du plan au mètre ruban.

## Piquets (0.4)

Deux scans réels d'une salle de bain ont dérivé de **2,8 cm puis 4,3 cm en hauteur**, mesurés en revisant le 0.
Sur un long scan de la fouille, la dérive doit donc être **mesurée**, pas supposée nulle.

**Sur le terrain**
- 3 ou 4 piquets aux angles de la fouille, en dehors de la zone à creuser.
- Une **plaquette** sur chaque tête :
  - environ 10 × 10 cm, dure, mate, de couleur vive ;
  - une vis au centre, qui sert à la fois de cible pour la croix et de point de départ du ruban ;
  - la même épaisseur sur chaque piquet.
- Si possible, les têtes réglées **au même niveau** au laser (le niveau du 0). Prendre le 0 sur la plaquette A.
- Au ruban, les 4 côtés **et** les 2 diagonales, de vis à vis :
  - le ruban tendu, le long des bords, jamais en travers de la fouille : la flèche d'un ruban tendu sur 10 m
    peut ajouter plusieurs centimètres ;
  - les diagonales donnent une mesure de trop, qui sert de contrôle.

**Dans l'app**
- Bouton **Piquet** : la croix sur la vis, à 30–60 cm. La visée se prend toute seule en une seconde, comme le 0,
  et le scan continue pendant ce temps.
- Repère jaune en AR. La ligne « Piquets (cm / 0) » donne la hauteur lue de chaque tête.
- **Revoir le piquet A** à la fin (menu du bouton) : l'écart entre les deux visées mesure la dérive.

**Dans la visionneuse**
- Un fichier `plan.json`, posé à côté de `scan.json`, donne les distances au ruban et les ouvertures :
  ```json
  { "piquets": { "tetes_au_niveau_du_0": true, "convention": "vis au centre de la plaquette",
                 "distances_m": { "A-B": 6.600, "B-C": 3.898, "C-D": 6.596, "D-A": 3.898, "A-C": 7.666, "B-D": 7.670 } },
    "ouvertures": [ { "nom": "Porte d'entrée 1", "type": "porte", "a": [1.20, -0.35], "b": [2.10, -0.35],
                      "bas_m": 0.0, "haut_m": 2.05 } ] }
  ```
  Les coordonnées des ouvertures sont en mètres, dans le repère du scan. Par convention, leurs hauteurs sont
  relatives au 0. Ouvertures et piquets se montrent sur le plan avec le bouton « Piquets ».
- Les distances peuvent aussi se saisir dans la carte **Piquets**.
- Pour chaque paire : ruban, LiDAR, écart. L'échelle LiDAR/ruban est la médiane des rapports. Une paire est
  marquée ⚠ quand |LiDAR − échelle × ruban| dépasse 2 cm et trois fois l'écart médian des autres paires
  (MAD). Il faut au moins 3 paires. C'est la **paire à contrôler** : l'écart peut venir du ruban comme de la
  dérive du LiDAR.
- L'**échelle LiDAR/ruban** est affichée, **non appliquée**.
- **Incertitude des cotes = dérive observée**, la plus grande valeur parmi :
  - le contrôle du 0, vertical ou à plat ;
  - les piquets revus ;
  - la hauteur lue des têtes, si elles sont au niveau du 0.

  Elle vaut au moins 1 cm dès qu'un contrôle existe. Le bandeau de la carte « Fouille et parois » dit d'où elle
  vient. Le volume de gravier est donné **± (incertitude × surface)**.
- Les ouvertures (portes, fenêtres) ne sont **pas détectées automatiquement** : un meuble devant un mur ou une
  zone non vue font de faux trous, une vitre est instable. Elles sont relevées avec l'outil Mesurer et
  écrites dans `plan.json`, puis dessinées sur le plan et dans les exports (calques PIQUETS et OUVERTURES).

**Pourquoi le plan n'est pas recalé sur les piquets**
- La dérive du suivi dépend du **temps**, pas de l'endroit.
- Une correction tirée des piquets et appliquée à tout le scan déplacerait aussi des zones vues tôt, qui
  étaient justes.
- Avec 3 piquets, un tel recalage passe exactement par eux et ne prouve rien.
- PROSPECTIF : correction par le temps (dérive interpolée entre deux visées datées), si le banc montre
  qu'elle réduit le pire écart sur des zones non utilisées pour la calculer.

**Vérifié avant livraison (banc Mac et node, sans iPhone)**
- Tests du moteur : visée, nommage A, B, C…, export `scan.json` version 3. Une visée invalide est écartée.
- Banc 80 m², 3 cm de dérive, 4 piquets plus A revu, bruit de visée simulé de 8 mm à plat :
  - têtes lues à +3 à +6 mm du 0 ;
  - écarts ruban/LiDAR de −1,8 à +1,3 cm ;
  - **A revu : 14 mm, pour environ 29 mm de vraie dérive entre ses deux visées.**

  Une seule revisée peut donc **sous-estimer** la dérive. Dans le banc en biseau de 20°, sans dérive, le bruit de
  visée seul a donné 19 mm. Ces deux chiffres viennent d'un seul tirage du bruit simulé (le même dans les deux
  bancs) : ils montrent que c'est possible, pas à quelle fréquence. L'incertitude affichée est un ordre de
  grandeur, pas une garantie.
- Node, sur des données synthétiques :
  - une distance au ruban fausse de +5 cm (A-C), ou de −3 cm (B-D), est la seule marquée ;
  - les calques PIQUETS et OUVERTURES sont présents dans le DXF et le SVG ;
  - un scan version 2 sans piquet donne le même résultat qu'avant.
- PROSPECTIF : le bruit réel de visée d'une plaquette sur l'iPhone, et la mise en page de la carte dans un vrai
  navigateur, ne sont pas encore vérifiés.

## Installer l'app sur l'iPhone

Il faut un iPhone **Pro** (12 Pro ou plus récent : LiDAR). Sur le Mac : Xcode 16.4 installé, Apple ID ajouté
dans Xcode › Réglages › Comptes. **Signature** : créer `ios/Config/Local.xcconfig` contenant la seule ligne
`DEVELOPMENT_TEAM = TON_ID` (identifiant d'équipe affiché dans Xcode › Réglages › Comptes ; l'équipe gratuite
« Personal Team » suffit). Ce fichier reste sur ta machine : il est exclu du dépôt par `.gitignore`.

1. Brancher l'iPhone au câble, le déverrouiller, « Faire confiance à cet ordinateur ».
2. Sur l'iPhone : Réglages › Confidentialité et sécurité › **Mode développeur** → activer (l'iPhone redémarre).
3. Sur le Mac, dans le Terminal, à la racine du dépôt : `bash ios/installer-iphone.sh`
   (compile, signe, installe et lance ; à lancer dans le Terminal du Mac : par SSH, la création du certificat échoue). Autre voie : ouvrir
   `ios/LidarPlan.xcodeproj`, choisir l'iPhone en haut de la fenêtre, puis **▶**.
4. Premier lancement : si iOS refuse d'ouvrir l'app, Réglages › Général › VPN et gestion de l'appareil ›
   ton Apple ID › Faire confiance.

Avec un Apple ID gratuit, l'app reste valable **7 jours** : il suffit de relancer ▶ (ou le script) pour la renouveler.

**Première installation** (testée sur iPhone 15 Pro Max sous iOS 27.2.1 avec Xcode 16.4 : ça marche). Il a fallu :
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
- Maille 5 cm possible : sur le banc 80 m² (Mac M2 Pro), le calcul prend ~1 % du budget par image, et le premier
  essai réel en 5 cm reçoit 60 images/s et en intègre ~17,5 sur l'iPhone. PROSPECTIF : à confirmer sur 80 m² réels.
- Faire des boucles qui repassent par des zones déjà vues (ARKit corrige alors sa dérive), finir sur le 0.
- 0.4 : viser chaque piquet en passant, puis revoir A et le 0 à la fin. Donner les distances au ruban dans
  `plan.json` ou dans la carte « Piquets » de la visionneuse.
- Faire le tour du trou à ~1 m du bord, iPhone vers le fond, puis descendre dedans et balayer le fond par bandes.
- Dans la visionneuse : zone « Sol sous un seuil » (le trou se sélectionne tout seul), niveau cible = dessus du
  gravier par rapport au 0 (ex. −1,05 m), densité du gravier, marge → volume et tonnage.
- Éviter le plein soleil direct sur le fond (portée LiDAR réduite) et les flaques (pas de mesure sur l'eau).
- Parois : passer à moins de 2,5 m de chacune jusqu'à ce que le tapis des murs soit bleu franc, du fond au bord.
  Finir en revisant le 0 : l'écart donne la dérive, que la visionneuse reporte sur chaque cote.

## Limites connues (bêta)

- **Dérive** : sur un long parcours, le suivi de l'iPhone dérive (des développeurs signalent une dérive accrue
  sous iOS 26.4+ sur les iPhone à LiDAR — non vérifié). Revenir au point de départ, et viser des piquets pour
  la mesurer (0.4). Les piquets contrôlent le plan, ils ne le recalent pas.
- **Chaque scan a son propre repère** : on ne fusionne pas encore deux scans.
- **Murs (0.3)** : une seule face est vue, donc pas d'épaisseur de mur. Pas de détection des portes et fenêtres
  (un miroir ou une vitre trompent le LiDAR). Les parois vues à plus de 2,5 m ne sont pas dans la grille de 2 cm.
- Les cases à cheval sur une paroi comptent pour moitié dans les volumes ; les cases douteuses (sol à plus de
  15 cm de la médiane de ses voisines) sont écartées et signalées.
- La vue 3D montre les cases (nuage), pas un maillage ; le maillage ARKit est dans `mesh.obj`
  (groupes : mur, sol, plafond, table, siege, fenetre, porte, autre).
- La visionneuse charge three.js (vue 3D) et JSZip (ouverture d'un .zip) depuis Internet : sans connexion,
  le plan s'affiche depuis `scan.json` mais ni la 3D ni le .zip.
- Publiée comme artefact Claude, la visionneuse n'exporte que le SVG (le DXF n'est pas dans la liste des formats
  que la plateforme laisse télécharger) : pour
  le DXF, ouvrir la visionneuse du dossier du scan sur l'ordinateur.

## Arborescence

```
ios/LidarPlan.xcodeproj         projet Xcode (dossier synchronisé : tout fichier ajouté dans ios/LidarPlan est compilé)
ios/LidarPlan/Core/             moteur sans ARKit (grille, grille fine des murs, projection, export, rendu du plan, tapis) — testable sur Mac
ios/LidarPlan/Scan/             ARKit / RealityKit : session de scan, tapis AR, écran de scan, journal de diagnostic
ios/LidarPlan/Library/          liste, détail, export zip
ios/Tests/main.swift            test sur fouille simulée :  swiftc -O LidarPlan/Core/*.swift Tests/main.swift -o /tmp/t && /tmp/t
ios/Tests/typecheck.sh          compilation complète sans Xcode (SDK iOS des Command Line Tools)
ios/Bench/main.swift            banc 80 m² (performances + justesse) : swiftc -O LidarPlan/Core/*.swift Bench/main.swift -o /tmp/b && /tmp/b [sortie] [maille] [murs]
                                scénarios : BENCH_TALUS=20 (parois en biseau, degrés) BENCH_RUGO=0.03 (terre bosselée, m) BENCH_DRIFT=0.03 (dérive, m)
                                BENCH_PIQUETS=1 (4 piquets visés + plan.json avec les distances au ruban simulées)
ios/installer-iphone.sh         compile, signe et installe sur l'iPhone branché (à lancer dans le Terminal du Mac)
viewer/index.html               visionneuse (artefact) : charge scan.json posé à côté, ou un .zip
tools/test_walls.mjs            test de l'analyse des parois (bloc BEGIN/END WALLS de la visionneuse) : node tools/test_walls.mjs [scan.json…]
tools/lidarplan_pack.py         range un scan avec sa visionneuse + résumé chiffré (Python standard)
tools/icone/icone.swift         dessine l'icône de l'app (Assets.xcassets/AppIcon) avec CoreGraphics, sur un Mac
samples/                        fouille simulée et démo de la visionneuse
```

## Format `scan.json` (version 3 depuis la 0.4 ; la visionneuse lit aussi les versions 1 et 2)

Unités : **millimètres entiers**. Repère ARKit : `y` vertical vers le haut (gravité), `x` et `z` horizontaux,
origine = position de l'iPhone au début du scan.

- `meta` : nom, date, maille (`grid.cellSize`, `grid.layerHeight` en m), réglages, compteurs, et pour le 0 :
  `referenceY` (m), `referencePoint` [x, y, z] (m), `referenceMode` (`depart` ou `visee`), `referenceSpread`
  (dispersion des mesures du 0, m), `closureDY` / `closureDH` (contrôle de dérive : écart vertical / écart à plat
  entre le 0 et sa dernière visée à moins de 5 cm, enregistrée après 20 s de scan, m).
- `voxels` : `[i, tranche, k, nb_points, x, y, z]` — une entrée par case (maille × 2 cm × maille, soit 10 × 2 × 10 cm en maille 10 cm) ayant ≥ 2 points ;
  `x, y, z` = barycentre exact des points.
- `floor` : `[i, k, x, z, floor_y, count, wall, top_y, structure, wall_x, wall_z]` — une entrée par case du plan :
  hauteur du sol, mur oui/non, haut de structure, position réelle de la face du mur.
- `trajectory` : `[t_ms, x, y, z]` — trajet de l'iPhone toutes les 0,2 s.
- **version 2** — `walls` : `[x, y, z, nb_points, nx·1000, nz·1000]` (champs dans `wall_fields`) — une entrée par
  case de 2 cm d'une surface raide (normale de chaque point à moins de 30° de l'horizontale : murs, parois, talus),
  gardée si elle a au moins 3 points dont les normales s'accordent ; `x, y, z` = barycentre exact, `nx, nz` =
  orientation horizontale moyenne, tournée vers l'endroit d'où l'iPhone l'a vue. Dans `meta` : `wallCell` (m),
  `wallCellCount`, `wallArea` (m², tuiles de 5 cm). Les pentes plus douces (biseau, éboulis) restent décrites
  par les `voxels`.
- **version 3** — `stakes` : `[nom, x, y, z, dispersion, t_s]` (champs dans `stake_fields`). Une ligne par visée
  de piquet ; un piquet revu apparaît plusieurs fois, dans l'ordre du temps. `dispersion` est l'écart 10–90 % des
  hauteurs de la série, en mm, ou `null` si la visée a été prise avec moins de 5 mesures cohérentes
  (« Prendre maintenant »). `t_s` est le temps d'enregistrement, en
  secondes. Dans `meta` : `stakes` (les mêmes visées, en m) et `stakeCount`.
