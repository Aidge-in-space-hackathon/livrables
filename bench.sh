#!/bin/sh
# Bench complet : compresse un dossier d'images sur la carte, avec puis sans FPGA, décode le résultat et mesure tout.
#
# usage : sh bench.sh [dossier d'images] [adresse SSH de la carte]
#   sh bench.sh                                       viveris-test s'il existe, sinon exemples
#   sh bench.sh viveris-test root@192.168.0.13
#   sh bench.sh exemples emulateur                    sans carte : résultats exacts, temps sans signification
#
# Réglages : CLE=clé SSH   SANS_CPU=1 : FPGA seulement   DIVISEUR=13 : FPGA ralenti à 76,9 MHz   PYTHON=python
# Chaque bench a son dossier dans resultats/ : bilan.txt, mesures.csv (une ligne par image), avant_apres.png.
set -e
cd "$(dirname "$0")"
IMAGES=${1:-}
CARTE=${2:-root@192.168.0.13}
PYTHON=${PYTHON:-python3}

arret() {
    echo "ERREUR : $1" >&2
    exit 1
}
if [ -z "$IMAGES" ]; then
    IMAGES=exemples
    ls viveris-test/*.png >/dev/null 2>&1 && IMAGES=viveris-test
fi
[ -d "$IMAGES" ] || arret "dossier absent : $IMAGES"
if [ "$CARTE" = emulateur ]; then
    [ -f build/encodeur_fpga_emul ] || arret "programmes absents : lancer d'abord make test"
elif [ ! -f build/encodeur_fpga ] || [ ! -f build/encodeur_cpu ]; then
    arret "programmes absents : lancer d'abord make"
fi
$PYTHON -c "import torch, numpy, PIL" 2>/dev/null ||
    arret "bibliothèques Python absentes : pip install -r requirements.txt, ou utiliser Docker (voir README.md)"

R=resultats/$(date +%Y-%m-%d_%Hh%Mm%S)
mkdir -p "$R"
echo "1. Préparation des images de $IMAGES"
$PYTHON outils/images.py "$IMAGES" "$R/images.bin"

if [ "$CARTE" = emulateur ]; then
    echo "2. Compression sous émulateur, moteur du FPGA simulé (plusieurs minutes pour 1 000 images)"
    qemu-arm-static build/encodeur_fpga_emul modele/params_fpga.bin modele/tables.bin "$R/images.bin" "$R/fpga.ais" 2 8 1 >"$R/fpga.log" 2>&1 ||
        arret "échec de l'encodeur FPGA simulé, voir $R/fpga.log"
    echo "emulateur" >>"$R/fpga.log"
    if [ -z "$SANS_CPU" ]; then
        qemu-arm-static build/encodeur_cpu modele/params_cpu.bin modele/tables.bin "$R/images.bin" "$R/cpu.ais" 2 32 >"$R/cpu.log" 2>&1 ||
            arret "échec de l'encodeur sans FPGA, voir $R/cpu.log"
        echo "emulateur" >>"$R/cpu.log"
    fi
else
    # Une seule connexion pour toutes les commandes : un éventuel mot de passe n'est demandé qu'une fois.
    # Le dossier temporaire ne contient que la connexion et une copie privée de la clé : ssh refuse une clé que d'autres
    # peuvent lire, ce qui est le cas des fichiers Windows vus depuis Docker.
    T=$(mktemp -d)
    set -- -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new -o ControlMaster=auto -o ControlPath="$T/ssh" -o ControlPersist=600
    if [ -n "$CLE" ]; then
        (umask 077 && cat "$CLE" >"$T/cle")
        set -- "$@" -i "$T/cle"
    fi
    fermer() { # ferme la connexion et efface la copie de la clé
        ssh -o ControlPath="$T/ssh" -O exit "$CARTE" 2>/dev/null || true
        [ ! -f "$T/cle" ] || rm "$T/cle"
        rmdir "$T" 2>/dev/null || true
    }
    trap fermer EXIT
    echo "2. Copie sur la carte $CARTE"
    ssh "$@" "$CARTE" "mkdir -p /tmp/aidge-bench" || arret "carte injoignable : $CARTE"
    scp -q "$@" build/encodeur_fpga build/encodeur_cpu fpga/fpga.bin modele/params_fpga.bin modele/params_cpu.bin modele/tables.bin \
        outils/carte.sh "$R/images.bin" "$CARTE:/tmp/aidge-bench/"
    for m in fpga cpu; do
        if [ $m = fpga ]; then
            echo "3. Compression avec le FPGA et les deux cœurs"
        elif [ -z "$SANS_CPU" ]; then
            echo "4. Compression sans le FPGA (environ 0,1 s par image)"
        else
            continue
        fi
        ssh "$@" "$CARTE" "cd /tmp/aidge-bench && chmod +x encodeur_fpga encodeur_cpu && DIVISEUR=${DIVISEUR:-11} sh carte.sh $m images.bin $m.ais" >"$R/$m.log" 2>&1 || {
            cat "$R/$m.log"
            arret "échec sur la carte"
        }
        scp -q "$@" "$CARTE:/tmp/aidge-bench/$m.ais" "$R/"
    done
    ssh "$@" "$CARTE" "rm -r /tmp/aidge-bench"  # libère la mémoire vive de la carte
fi

echo "5. Décodage et mesure de la qualité"
$PYTHON outils/bilan.py modele/ft115.pt "$R"
echo "Détails dans $R : bilan.txt, mesures.csv, avant_apres.png"
