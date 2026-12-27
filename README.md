<p align="center"><img src="Resources/AppIcon.svg" width="128" alt=""></p>

# Magnétoscope SECAM

Numérise en **couleur** les cassettes VHS françaises (SECAM) sur Mac, avec un adaptateur USB bon marché prévu seulement pour le PAL et le NTSC.

Ces adaptateurs « EasyCAP » récents, à puce MacroSilicon MS2107 ou MS2106E, donnent avec une cassette SECAM une image grise ou couverte de parasites colorés. Pourtant, la couleur n'est pas perdue : elle est encore cachée dans les données envoyées au Mac. Cette application la retrouve par calcul, en direct.

## Utilisation

1. Branchez le magnétoscope sur l'adaptateur (prise jaune pour l'image, rouge et blanche pour le son), et l'adaptateur sur le Mac.
2. Ouvrez **Magnétoscope SECAM** et mettez la cassette en lecture : l'image apparaît en couleur.
3. Enfoncez la touche rouge pour enregistrer : le compteur démarre.
4. À la fin, cliquez de nouveau sur la touche rouge et donnez un titre.

La vidéo est rangée dans votre dossier **Vidéos** (`~/Movies`). La touche à côté de la rouge, marquée d'une pellicule, l'ouvre.

- **Pour ne rien manquer du début**, enfoncez la touche rouge *avant* de lancer la cassette : l'enregistrement démarre à la première image reçue. Si le magnétoscope affiche un menu ou de la neige, cela compte déjà comme une image.
- Un titre déjà utilisé n'écrase rien : la nouvelle vidéo s'appelle « Noël 2 ».
- Comptez environ **2,8 Go par heure**. Le Mac ne se met pas en veille pendant l'enregistrement.
- Fermez QuickTime et les autres logiciels qui utilisent l'adaptateur.

### Réglages

<p align="center"><img src="Resources/Television.svg" width="760" alt="La fenêtre : un téléviseur des années 80, avec l'image à gauche, l'afficheur et les touches à droite"></p>

Les commandes n'ont pas de texte : passez la souris dessus, l'afficheur rouge dit à quoi elles servent. Une touche enfoncée, voyant allumé, est active. Au premier lancement, l'image et le son sont laissés tels quels : enfoncez ce qui vous plaît, l'effet est immédiat. Sauf **Écoute**, ces réglages s'appliquent aussi à la vidéo enregistrée ; on peut les changer pendant un enregistrement, et l'application les retient.

| Commande | Dessin | Effet | À savoir |
|---|---|---|---|
| **Écoute** | haut-parleur | coupe ou remet le haut-parleur du Mac | ne change pas le son enregistré |
| **Son amplifié** | triangle qui monte | renforce le son, très faible à la sortie de l'adaptateur, et réduit le souffle de la bande | à enfoncer si le son est trop faible |
| **Anti-bruit couleurs** | points de couleur barrés | efface les traînées colorées | le plus utile ; peut atténuer de très petites taches de couleur pâle |
| **Anti-halos** | disque bordé de couleurs, barré | efface les bords colorés autour des objets | à enfoncer seulement si vous en voyez : sinon, les couleurs bavent vers la droite et pâlissent |
| **Couleurs nettes** | triangle rouge et bleu | resserre les contours des couleurs | renforce un peu le bruit : à essayer avec **Anti-bruit couleurs** |
| **Couleur**, bouton rotatif du haut | disques de plus en plus colorés | rend les couleurs plus vives, de 20 % par position, jusqu'à 80 % | renforce autant le bruit de couleur ; sur 2, compense à peu près ce qu'**Anti-halos** retire |
| **Anti-grain**, bouton rotatif du bas | disques de moins en moins tachetés | 1 : calme le fourmillement, surtout là où rien ne bouge ; 2 : même en mouvement | sur 2, efface aussi les détails les plus fins, comme les cheveux |

La fenêtre montre l'image à sa taille réelle, 768 × 576. Faites-la glisser par le bois du téléviseur, et changez sa taille par ses bords : elle garde ses proportions. Pour quitter, utilisez le menu ou ⌘Q.

## Installation

Il faut macOS 10.15 (Catalina) ou plus récent, sur Mac Intel ou Apple Silicon.

1. Téléchargez `MagnetoscopeSECAM.zip` depuis la page [Releases](https://github.com/tardyp/secam_recorder/releases/latest) et ouvrez-le.
2. Glissez l'application dans le dossier **Applications**.
3. La première fois, faites un **clic droit** sur l'application, puis **Ouvrir**. L'application n'est pas signée par un compte développeur Apple, donc macOS demande une confirmation. Depuis macOS 15, il faut passer par *Réglages Système › Confidentialité et sécurité › Ouvrir quand même*.
4. Autorisez l'accès à l'**appareil photo** et au **microphone** : c'est ainsi que macOS désigne l'image et le son de l'adaptateur.

### Mon adaptateur est-il compatible ?

Dans *Informations système › USB*, l'adaptateur doit avoir l'identifiant de vendeur `0x534d` et l'identifiant de produit `0x0021`. L'application a été mise au point avec un seul modèle (version 21.01). Les anciens MS2106 portent le même identifiant, mais n'ont pas été essayés.

## Comment ça marche

### Le problème

PAL et SECAM ont le même nombre de lignes (625) et d'images par seconde (25). Un décodeur PAL affiche donc correctement le noir et blanc d'une cassette SECAM. C'est la couleur qui diffère :

| | PAL | SECAM |
|---|---|---|
| Modulation | amplitude et phase | **fréquence (FM)** |
| Par ligne | les deux composantes de couleur | **une seule**, en alternance : Db, puis Dr |
| Sous-porteuse | 4,43361875 MHz | 4,250 MHz (Db) et 4,40625 MHz (Dr) |

### L'idée

Pour décoder le PAL, la puce multiplie le signal de couleur par son oscillateur à 4,43 MHz, en cosinus et en sinus. Elle obtient les composantes U et V.

Avec du SECAM, U et V n'ont aucun sens comme couleurs. En revanche, le nombre complexe `U + jV` est exactement la **sous-porteuse FM ramenée près de 0 Hz**. C'est le principe d'une radio logicielle : la puce sert de tuner et le Mac fait la démodulation.

Il faut pour cela le mode **non compressé** 720×576 de l'adaptateur (YUV 4:2:2), car la compression MJPEG abîmerait ce signal.

### Antériorité du principe

Ramener le SECAM près de 0 Hz avec le démodulateur en quadrature du PAL et du NTSC n'est pas une idée nouvelle : des puces de décodage multistandard le font en interne.

- **[Brevet US 6,215,528](https://image-ppubs.uspto.gov/dirsearch-public/print/downloadPdf/6215528)** (Deutsche Thomson-Brandt, 2001) : un mélangeur en quadrature à fréquence unique remplace le filtre de Hilbert habituel, ce qui permet au PAL, au NTSC et au SECAM de partager le même circuit.
- **[Brevet US 7,474,357](https://patents.google.com/patent/US7474357B1/en)** (Conexant, 2009) : le SECAM est ramené en bande de base comme le PAL et le NTSC, avec un oscillateur à fréquence fixe, puis passe dans un filtre en cloche complexe. C'est très proche de la chaîne utilisée ici.
- **[Fiche technique du SAF7118](https://www.nxp.com/docs/en/data-sheet/SAF7118.pdf)** (NXP) : des filtres en cloche en bande de base traitent les signaux FM à 0° et 90°, avant la démodulation de phase et la désaccentuation.

La différence est qu'ici, la puce ne sait pas décoder le SECAM. Le Mac termine le travail à partir de sa sortie PAL, et doit d'abord défaire ce qu'elle a ajouté : l'étirement vertical, l'inversion de V et l'écart de gain entre U et V.

### Les étapes

```mermaid
flowchart TD
    A[Image brute 720×576<br>YUV 4:2:2] --> B[1. Retrouver les vraies lignes]
    B --> C[2. Égaliser U et V<br>et filtrer en cloche]
    C --> D[3. Démoduler la FM]
    D --> E[4. Identifier Db et Dr<br>et le signe de V]
    E --> F[5. Supprimer les halos si demandé,<br>désaccentuer et nettoyer]
    F --> R[6. Réduire le bruit<br>selon les réglages]
    B -->|luminance| R
    R --> G[7. Recomposer l'image]
    G --> H[Aperçu en direct]
    G --> I[Fichier H.264 + AAC]
```

**1. Retrouver les vraies lignes.** L'adaptateur n'envoie qu'une trame sur deux, soit environ 275 lignes utiles, étirées à 576 par interpolation linéaire. Chaque ligne reçue est donc un mélange de deux lignes voisines, l'une Db et l'autre Dr. Comme il y a deux fois plus d'équations que d'inconnues, on inverse ce mélange par moindres carrés (matrice tridiagonale). Le pas est de 0,47675 ligne. Le décalage dépend de la trame envoyée, et l'adaptateur en change parfois en cours de route : il est donc vérifié à chaque image.

**2. Égaliser et filtrer.** La puce n'applique pas le même gain à U et à V (rapport mesuré : 1,4456). On le corrige, puis on applique le filtre « en cloche » de tout récepteur SECAM, centré sur 4,286 MHz. Le filtre a besoin de ce qui précède : à gauche de l'image, on prolonge la sous-porteuse au repos, comme avant chaque ligne. Sans cela, le bord gauche serait teinté de violet.

**3. Démoduler.** La fréquence est la vitesse de rotation de `z = U + jV` d'un échantillon au suivant, à 6,75 MHz :

$$f[n] = \frac{6{,}75}{2\pi}\,\arg\left(z[n]\,\overline{z[n-1]}\right) \text{ MHz}$$

On en déduit $D_b = (f - 4{,}250)/0{,}230$ et $D_r = (f - 4{,}40625)/0{,}280$, avec $f$ ramenée à sa valeur absolue.

**4. Identifier les lignes.** En PAL, V est inversé une ligne sur deux. La puce applique cette inversion à l'aveugle et en perd parfois le rythme au milieu d'une image, ce qui rendrait le bas de l'image tout bleu. Pour chaque ligne, on calcule la vraisemblance de chaque cas (Db ou Dr, V inversé ou non), puis un algorithme de **Viterbi** choisit la suite la plus cohérente sur toute l'image. Dans un ciel bien bleu, la fréquence ne suffit pas : on vérifie aussi que l'amplitude, une fois filtrée, reste la même d'une ligne à l'autre.

**5. Nettoyer.** On applique la désaccentuation du standard SECAM (85 kHz / 255 kHz). Les parasites typiques de la FM sont remplacés par la médiane des lignes voisines de même composante. Là où la bande a perdu le signal, l'amplitude de la sous-porteuse s'effondre : la couleur est alors reprise des lignes voisines où elle est restée bonne.

Avant cela, le réglage **Anti-halos** corrige un défaut de lecture. Un magnétoscope SECAM divise par 4 la fréquence de la sous-porteuse avant de l'enregistrer, et renforce ses bandes latérales. À la lecture, il doit défaire ce renforcement avec un filtre en cloche à 1,07 MHz, puis multiplier par 4. Sans ce filtre, chaque contour de couleur est suivi d'un halo. L'application reconstitue la porteuse divisée par 4 à partir de la phase, sachant que son amplitude était constante, lui applique le filtre, puis reprend la fréquence. Sur les cassettes d'essai lues sans ce filtre, le halo passe de 70 à 90 % du contour à environ 1 %. Les contours restent plus doux qu'avec un bon magnétoscope, surtout dans les rouges, car l'amplitude perdue ne se retrouve pas entièrement.

**6. Réduire le bruit**, si les réglages le demandent. Le bruit change d'une ligne et d'une image à l'autre, alors que la scène change peu : une moyenne l'efface.

- *Couleurs* : chaque point est moyenné avec ceux de même composante des lignes voisines et des deux images précédentes. Un point ne compte que si ses alentours se ressemblent, en couleur et en luminance, au bruit près. Le niveau du bruit est mesuré en continu. Ainsi, ce qui bouge ne laisse pas de traînée.
- *Netteté* : les magnétoscopes étalent les contours des couleurs sur 2 à 4 µs. Un filtre renforce les fréquences au-dessus de 200 kHz, 2 fois au plus.
- *Grain* : la même moyenne, sur la luminance, avec les deux images précédentes et, sur la position 2, les lignes voisines.

**7. Recomposer.** Comme dans un téléviseur SECAM, chaque ligne reprend la composante manquante de ses voisines. La luminance est filtrée au-dessus de 3,4 MHz pour retirer le reste de sous-porteuse. Le bouton **Couleur** multiplie les deux composantes par un même nombre ; une couleur déjà vive s'arrête à la limite permise sans changer de teinte.

Le décodage dispose de 40 ms par image. Sur un Mac Apple Silicon (M1), il prend environ 2 ms, et moins de 4 ms avec tous les réglages de l'image. Sur un Mac Intel de 2018 (Core i7 à 3,2 GHz, machine partagée de GitHub), il prend 3 à 4 ms, et 6 à 8 ms avec tous les réglages. Les Mac Intel plus anciens sont plus lents ; cette version n'y a pas encore été chronométrée.

### Le son

La puce annonce au Mac un son **mono à 96 kHz**, alors qu'elle envoie du **stéréo à 48 kHz** : un échantillon à gauche, un à droite, et ainsi de suite. Laissé tel quel, macOS mélange les deux voies. Si une seule prise est alimentée, comme avec un magnétoscope mono, le son est mélangé à du silence et perd la moitié de son niveau.

L'application lit donc les échantillons bruts et sépare les deux voies. Si l'une est silencieuse, l'autre est copiée des deux côtés. Si **Son amplifié** est enfoncé, elle fait ensuite deux choses :

- **Réduire le souffle.** Le son est découpé en 20 bandes de fréquence. La parole et la musique vont et viennent dans chaque bande, alors que le souffle ne s'arrête jamais : le niveau le plus bas des 4 dernières secondes donne donc celui du souffle. Les bandes qui en sont proches sont atténuées : de 8 dB au plus dans la zone des voix, et jusqu'à 20 dB au-dessus de 10 kHz, où une VHS ne contient presque que du souffle. Les bandes sont larges, comme celles de l'oreille : un découpage plus fin supprime plus de souffle, mais donne aux voix un son de « tunnel métallique ».
- **Amplifier** de 16 dB, avec un limiteur contre la saturation.

### Format d'enregistrement

| Réglage | Valeur | Raison |
|---|---|---|
| Vidéo | H.264 High, 6 Mbit/s | large pour cette définition : le bruit d'une VHS se compresse mal |
| Image | 720×576, pixels 16:15, 25 i/s | affichée en 4:3 ; pas de désentrelacement à faire |
| Couleur | BT.601, primaires EBU | celles de la télévision européenne |
| Son | AAC stéréo, 192 kbit/s, 48 kHz, et, si **Son amplifié** est enfoncé, 16 dB de plus et moins de souffle | l'adaptateur fournit un son très faible, sans réglage de volume ; un limiteur évite la saturation |
| Fichier | `.mov` écrit par fragments de 10 s | reste lisible même après une coupure de courant |

### Données brutes

Pour mettre au point le décodage ou écrire des tests, cochez **Enregistrement › Enregistrer aussi les données brutes** dans la barre des menus avant d'enregistrer. Un dossier « *titre* (données brutes) » est alors créé à côté de la vidéo, avec ce que l'adaptateur a envoyé, avant tout traitement :

| Fichier | Contenu |
|---|---|
| `video.yuv` | images 720×576 YUV 4:2:2 (Y0 Cb Y1 Cr) à la suite, 829 440 octets chacune : l'entrée de `Decoder.decode` |
| `audio.pcm` | son stéréo 48 kHz, entiers 16 bits petit-boutistes, voies alternées |
| `index.csv` | pour chaque image ou bloc de son, dans l'ordre d'écriture : type, instant de capture (`value / timescale`, en secondes) et taille en octets |

Comptez **1,2 Go par minute** : quelques secondes suffisent pour un test. L'option est décochée à chaque lancement, et les données brutes s'arrêtent d'elles-mêmes s'il reste moins de 5 Go sur le disque ; la vidéo, elle, continue. Pour les relire :

```sh
ffplay -f rawvideo -pixel_format yuyv422 -video_size 720x576 -framerate 25 video.yuv
ffplay -f s16le -ar 48000 -ch_layout stereo audio.pcm
```

### Limites

- L'adaptateur n'envoie que 25 trames par seconde sur 50 : la définition verticale est réduite de moitié et les mouvements sont un peu moins fluides qu'à la télévision.
- Sans **Anti-bruit couleurs**, il reste du bruit de couleur, surtout visible dans les zones sombres.
- L'application suppose que la cassette est en SECAM. Les couleurs d'une cassette PAL ou NTSC seraient fausses : pour celles-ci, QuickTime suffit.

## Compiler

Avec Xcode installé :

```sh
./scripts/build_app.sh
```

L'application est créée dans `dist/`.

| Fichier de `Sources/SecamRecorder` | Rôle |
|---|---|
| `Capture.swift` | adaptateur USB et distribution des images |
| `Sound.swift` | séparation des voies, amplification et écoute en direct |
| `Denoiser.swift` | réduction du souffle |
| `Recording.swift` | écriture du fichier |
| `RawRecording.swift` | écriture des données brutes |
| `RawPlayer.swift` | lecture des données brutes, en mode test |
| `MonitorView.swift` | aperçu en direct |
| `Library.swift` | noms des fichiers |
| `AppController.swift` | fenêtre et enregistrement |
| `Television.swift` | téléviseur qui remplit la fenêtre |
| `Controls.swift` | touches et bouton rotatif |
| `LedDisplay.swift` | afficheur rouge |
| `Settings.swift` | réglages de l'image et du son |

Le téléviseur est dessiné dans `Resources/Television.svg`. Après une retouche, `swift scripts/render_television.swift` refait les images de `Resources/Television`.

Le décodage SECAM est dans `Sources/SecamCore` : `Decoder.swift` enchaîne les étapes de `Stages.swift`, puis `Restoration.swift` réduit le bruit. Les boucles les plus longues sont en C dans `Sources/SecamKernels`, vectorisées pour Apple Silicon (NEON) et pour Intel (AVX2 si le processeur en dispose, sinon SSE, avec le même résultat au bit près).

### Essayer les réglages sans cassette

Cliquez **trois fois sur l'écran** du téléviseur : l'application lit en boucle, avec le son, les dossiers de données brutes placés dans `test_data/raw/`, comme si l'adaptateur les envoyait. L'afficheur indique lequel, par exemple `TEST 3/9`. Toutes les commandes fonctionnent, même l'enregistrement. Trois autres clics ramènent à l'adaptateur. `test_data` est cherché dans les dossiers qui contiennent l'application : lancez donc celle de `dist/`.

### Tester le décodeur

```sh
./scripts/testdata/fetch_vectors.sh
swift test -c release
./scripts/bench.sh
```

Le premier script télécharge 60 Mo dans `test_data/vectors/` : quatre courts extraits de vraies cassettes, sans le son, et une mire synthétique, avec les images attendues. Les tests décodent ces extraits et comparent. D'un processeur à l'autre, quelques octets par million peuvent différer d'un niveau, pas plus. `bench.sh` mesure la durée du décodage et la compare à celles de la dernière version publiée et du commit précédent.

GitHub fait la même chose à chaque envoi, sur un Mac Intel et sur un Mac Apple Silicon ; sur Intel, les tests passent aussi sans AVX2 dans les boucles en C, à peu près comme sur les plus vieux Mac. Les durées sont dans le résumé de chaque exécution, sur la page [Actions](https://github.com/tardyp/secam_recorder/actions).

Après un changement voulu du résultat, `scripts/testdata/pack_vectors.sh` enregistre de nouveau les images attendues et prépare l'archive, à publier sous un nouveau nom ; mettez ensuite à jour l'adresse et l'empreinte dans `fetch_vectors.sh`.

Pour comparer aussi chaque étape du décodeur, ce script remplit le reste de `test_data/` à partir de la mire et de trois captures RF de cassettes françaises publiées sur archive.org (Mac Apple Silicon, [uv](https://docs.astral.sh/uv/) et ffmpeg requis ; plusieurs gigaoctets à télécharger, environ 20 Go sur le disque) :

```sh
./scripts/testdata/all.sh
```

Les résultats de chaque étape sont enregistrés dans `test_data/snapshots/` ; sans eux, ce test est ignoré. Chaque instantané contient les tableaux (`.npy`), les paramètres (`meta.json`) et une image à regarder (`preview.png`). Après un changement voulu du résultat, enregistrez-les aussi de nouveau, avec `scripts/testdata/make_snapshots.sh`.

Pour ajouter vos propres données brutes : `scripts/testdata/import_raw.py <dossier> --name <nom>`, puis de nouveau `all.sh`. Il faut au moins 82 images, soit un peu plus de 3 secondes. `scripts/research/` sert à mesurer le bruit et à essayer d'autres traitements (voir `IDEAS.md`).

## Remerciements

Les travaux de [BertoldVdb/ms-tools](https://github.com/BertoldVdb/ms-tools), [alexbsys/macrosilicon_ms2107_research](https://github.com/alexbsys/macrosilicon_ms2107_research) et [kraln/macrosilicon_firmware](https://github.com/kraln/macrosilicon_firmware) ont aidé à comprendre la puce.

## Licence

[MIT](LICENSE)
