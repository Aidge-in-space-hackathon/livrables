# AIDGE IN SPACE : compression d'images par réseau de neurones sur PYNQ-Z2

Challenge Aidge 2026, sujet Viveris et CNES : réduire le volume d'images envoyé par un rover lunaire, en les compressant à bord, sur une carte CPU + FPGA.

**Résultat : 12,7 ms par image, des fichiers 25,6 fois plus petits, à 34,79 dB.** Mesuré sur la carte avec `bench.sh`, sur les 1 248 images de test Viveris :

| | FPGA + 2 cœurs | 2 cœurs, sans FPGA |
| :- | -: | -: |
| Temps par image 64x64 | **12,7 ms** | 97,6 ms |
| Images par seconde | 79 | 10 |
| Charge des deux cœurs | 68 % | 97 % |
| Mémoire occupée | 61 Mo * | 27 Mo |
| Bits par pixel (24 à l'origine) | 0,936 | 0,937 |
| Qualité moyenne (PSNR) | **34,79 dB** | 34,79 dB |

\* Près de 300 Mo pendant environ une seconde au démarrage, le temps de trouver des blocs de mémoire contigus pour le FPGA.

## L'essentiel en quatre commandes

Il faut seulement [Docker](https://docs.docker.com/get-docker/) et [Git](https://git-scm.com/downloads). Remplacer `192.168.0.13` par l'adresse de la carte.

```sh
git clone https://github.com/Aidge-in-space-hackathon/livrables.git && cd livrables
docker build -t aidge-livrable .
docker run --rm -v "${PWD}:/app" aidge-livrable make
docker run --rm -it -v "${PWD}:/app" aidge-livrable sh bench.sh viveris-test root@192.168.0.13
```

Avec l'ancien Windows PowerShell 5, taper les deux commandes de la première ligne séparément : il ne connaît pas `&&`.

## 1. Ouvrir un terminal avec tous les outils

Toutes les commandes des parties suivantes se tapent dans ce terminal, à la racine du dépôt.

**Avec Docker**, sous Windows (PowerShell), macOS ou Linux :

```sh
docker build -t aidge-livrable .
docker run --rm -it -v "${PWD}:/app" aidge-livrable bash
```

**Ou directement sous Ubuntu 24.04** :

```sh
sudo apt update
sudo apt install make gcc-arm-linux-gnueabihf libc6-dev-armhf-cross qemu-user-static g++ verilator curl openssh-client python3-venv
python3 -m venv .venv
. .venv/bin/activate
pip install -r requirements.txt
```

## 2. Compiler et vérifier, sans carte

| Commande | Effet |
| :- | :- |
| `make` | Compile `build/encodeur_fpga` (version finale) et `build/encodeur_cpu` (sans FPGA) |
| `make test` | Exécute les deux encodeurs sous émulateur. Doit afficher quatre fois `RÉUSSI` |
| `make simulation` | Simule le moteur Verilog cycle par cycle. Doit afficher deux fois `TOUT EXACT` |
| `make poids` | Refait les poids entiers à partir de `modele/ft115.pt`. Doit finir par `Identiques aux fichiers fournis` |
| `make propre` | Efface les fichiers compilés, garde `resultats/` |
| `make CC=arm-xilinx-linux-gnueabihf-gcc` | Compile avec un autre compilateur, par exemple celui d'un SDK PetaLinux |

## 3. Préparer la carte

La carte doit tourner sous Linux (PetaLinux 2024.1 dans nos essais) et accepter une connexion SSH en `root`.

```sh
ssh root@192.168.0.13 "uname -m; which devmem fpgautil"
```

La réponse attendue est `armv7l`, puis les chemins de `devmem` et de `fpgautil`, qui servent à régler et à charger le FPGA.

Si la carte demande un mot de passe, le bench ne le demande qu'une fois. Pour ne plus le taper, créer une clé et l'installer :

```sh
ssh-keygen -t ed25519 -N "" -f cle_carte
ssh root@192.168.0.13 "mkdir -p ~/.ssh && cat >> ~/.ssh/authorized_keys" < cle_carte.pub
```

Ajouter ensuite `CLE=cle_carte` devant les commandes du bench. Ne pas publier ce fichier : Git l'ignore déjà.

## 4. Lancer le bench

```sh
sh bench.sh viveris-test root@192.168.0.13
```

En trois minutes environ, le script copie les programmes sur la carte, compresse les images avec puis sans le FPGA, les décode, affiche les mesures et vérifie que les fichiers sont identiques aux nôtres, octet par octet (`VÉRIFIÉ`).

| Besoin | Commande |
| :- | :- |
| Essai rapide, 8 images | `sh bench.sh exemples root@192.168.0.13` |
| Seulement le FPGA, environ 1 minute | `SANS_CPU=1 sh bench.sh viveris-test root@192.168.0.13` |
| Avec une clé SSH | `CLE=cle_carte sh bench.sh viveris-test root@192.168.0.13` |
| FPGA ralenti à 76,9 MHz | `DIVISEUR=13 sh bench.sh viveris-test root@192.168.0.13` |
| Ses propres images PNG ou JPEG | `sh bench.sh mon_dossier root@192.168.0.13` |
| Sans carte | `make test`, puis `sh bench.sh exemples emulateur` |
| Compiler et lancer d'un coup | `make bench IMAGES=viveris-test CARTE=root@192.168.0.13` |

- Les images plus grandes que 64x64 sont découpées. Les bords qui ne remplissent pas une tuile sont ignorés.
- Sous émulateur, les fichiers produits sont exacts, mais les temps ne veulent rien dire.
- Avec 8 images, le temps affiché est plus long (environ 18 ms) : le FPGA et le processeur n'ont pas assez de travail en parallèle.
- Le système de la carte n'est pas modifié : tout se passe dans `/tmp/aidge-bench`, effacé à la fin.

### Lire les résultats

Chaque bench crée un dossier `resultats/<date>/` :

| Fichier | Contenu |
| :- | :- |
| `bilan.txt` | Le tableau affiché à la fin : `cat resultats/*/bilan.txt` |
| `mesures.csv` | Taille, bits par pixel et PSNR de chaque image |
| `avant_apres.png` | Images originales et décodées, de la moins bonne à la meilleure |
| `fpga.ais`, `cpu.ais` | Fichiers compressés par la carte |
| `fpga.log`, `cpu.log` | Temps de chaque étape, charge du processeur, mémoire |

## 5. Refaire le bench à la main

Ce que fait `bench.sh`, étape par étape :

```sh
# images au format lu par la carte
python3 outils/images.py exemples build/images.bin

# copie sur la carte
ssh root@192.168.0.13 "mkdir -p /tmp/aidge-main"
scp build/encodeur_fpga build/encodeur_cpu fpga/fpga.bin modele/*.bin outils/carte.sh build/images.bin root@192.168.0.13:/tmp/aidge-main/

# compression avec le FPGA, puis sans
ssh root@192.168.0.13 "cd /tmp/aidge-main && chmod +x encodeur_* && sh carte.sh fpga images.bin fpga.ais"
ssh root@192.168.0.13 "cd /tmp/aidge-main && sh carte.sh cpu images.bin cpu.ais"

# récupération et comparaison à la référence
scp "root@192.168.0.13:/tmp/aidge-main/*.ais" build/
cmp build/fpga.ais exemples/reference_fpga.ais && echo identique

# nettoyage de la carte
ssh root@192.168.0.13 "rm -r /tmp/aidge-main"
```

## 6. Changer de modèle

Le modèle doit être un `bmshj2018-factorized` à 128 canaux internes et 192 canaux de sortie. Le FPGA n'est pas à refaire.

```sh
make build/kodak/.complet        # télécharge les 8 images qui règlent la quantification
python3 outils/exporter.py mon_modele.pt --cible fpga --kodak build/kodak --sortie build/nouveau_fpga
python3 outils/exporter.py mon_modele.pt --cible cpu --kodak build/kodak --sortie build/nouveau_cpu
cp build/nouveau_fpga/params.bin modele/params_fpga.bin
cp build/nouveau_cpu/params.bin modele/params_cpu.bin
cp build/nouveau_fpga/tables.bin modele/tables.bin
cp mon_modele.pt modele/ft115.pt # le décodage du bench utilise ce fichier
```

Le bench affichera alors `DIFFÉRENT` sur nos jeux d'images, ce qui est normal. Pour revenir à notre modèle : `git checkout modele`.

## 7. Refaire la configuration du FPGA

Utile seulement après une modification du Verilog. Les outils libres nécessaires ne sont pas dans l'image Docker : voir [`fpga/README.md`](fpga/README.md).

```sh
make bitstream FPGA=/chemin/des/outils   # environ 10 minutes
cp fpga/sortie/fpga.bin fpga/fpga.bin
sh bench.sh viveris-test root@192.168.0.13
```

## En cas de problème

| Message | Solution |
| :- | :- |
| `programmes absents` | Lancer `make` (ou `make test` pour l'émulateur) |
| `carte injoignable` | Vérifier l'adresse avec `ping`, le câble, et que la carte a démarré |
| `REMOTE HOST IDENTIFICATION HAS CHANGED` | `ssh-keygen -R 192.168.0.13` |
| `outil absent de l'image Linux de la carte` | Utiliser l'image PetaLinux du challenge |
| `memoire trop morcelee` | Redémarrer la carte, puis relancer |
| `DIFFÉRENT` | Relancer avec `DIVISEUR=13` : cette carte supporte peut-être moins bien la fréquence |

Tout a été testé sur une seule carte PYNQ-Z2.

## Contenu du dépôt

| Dossier ou fichier | Contenu |
| :- | :- |
| `src/` | Encodeur en C : version FPGA, version sans FPGA, codeur arithmétique |
| `Makefile`, `Dockerfile`, `requirements.txt` | Compilation et dépendances |
| `bench.sh` | Bench complet sur la carte |
| `modele/` | Modèle entraîné `ft115.pt`, encodeur ONNX, poids entiers lus par la carte |
| `fpga/` | Moteur de calcul en Verilog, sa simulation et `fpga.bin`, prêt à charger |
| `outils/` | Scripts Python, et script lancé sur la carte |
| `viveris-test/` | 1 248 images de test fournies par Viveris |
| `exemples/` | 8 images d'exemple et leurs résultats attendus |

Le modèle est celui de Ballé et al. (2018), version factorisée, converti en entiers 8 bits. Seul l'encodeur tourne à bord, le décodage se fait au sol.

## Autres dépôts de l'équipe

- [aidge-board](https://github.com/Aidge-in-space-hackathon/aidge-board) : version de référence exportée avec Aidge, essais LoCod, comparaison avec BPG.
- [AIDGE-IN-SPACE](https://github.com/EmmanuelG-tech/AIDGE-IN-SPACE) : entraînement et évaluation des modèles.
