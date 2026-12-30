#!/bin/sh
# Lancé sur la carte par bench.sh : compresse un fichier d'images et relève la mémoire occupée.
# usage : carte.sh fpga|cpu images.bin sortie.ais
#   fpga : charge le FPGA et règle son horloge (root obligatoire), puis utilise le FPGA et les deux cœurs.
#   cpu  : deux cœurs seulement.
#   DIVISEUR=13 carte.sh ... : horloge du FPGA à 1000/13 = 76,9 MHz, au lieu de 1000/11 = 90,9 MHz (de 10 à 20).
# Affiche les mesures de l'encodeur en JSON, et finit par memoire_ko=...
D=$(cd "$(dirname "$0")" && pwd)  # dossier de ce script, avec les programmes et les poids
MODE=$1
E=$2
S=$3
DIVISEUR=${DIVISEUR:-11}

arret() {
    echo "ERREUR : $1" >&2
    exit 1
}
[ -f "$E" ] && [ -n "$S" ] || arret "usage : carte.sh fpga|cpu images.bin sortie.ais"
[ "$(uname -m)" = armv7l ] || arret "ce programme est fait pour la PYNQ-Z2 (armv7l), pas pour $(uname -m)"
: >"$S" || arret "écriture impossible : $S"  # vide un éventuel ancien résultat, pour ne pas le prendre pour le nouveau

CHIEN=/dev/null
if [ "$MODE" = fpga ]; then
    [ "$(id -u)" = 0 ] || arret "le FPGA demande d'être root (accès à /dev/mem)"
    for outil in devmem fpgautil; do
        command -v $outil >/dev/null || arret "outil absent de l'image Linux de la carte : $outil"
    done
    case $DIVISEUR in
        1[0-9] | 20) ;;
        *) arret "DIVISEUR doit être compris entre 10 et 20" ;;
    esac
    # L'horloge du FPGA vient de la PLL d'entrées-sorties, à 20 x 50 MHz sur l'image fournie pour le challenge.
    [ "$(devmem 0xF8000108)" = 0x00014000 ] ||
        echo "Attention : PLL réglée autrement que sur l'image du challenge, fréquence du FPGA incertaine." >&2
    export MHZ=$(awk "BEGIN { print 1000 / $DIVISEUR }")  # transmis au programme, qui estime ses attentes
    sync                                                  # écrit les fichiers en attente, au cas où la carte redémarrerait
    [ -c /dev/watchdog ] && CHIEN=/dev/watchdog           # image sans chien de garde : on s'en passe
fi
exec 3>$CHIEN  # ouvrir ce fichier arme le chien de garde, qui redémarre la carte si elle se bloque

if [ "$MODE" = fpga ]; then
    # Horloge FCLK0 : déverrouille les registres, puis 1000 MHz / DIVISEUR. Elle reste ainsi jusqu'au redémarrage de la carte.
    devmem 0xF8000008 32 0xDF0D
    devmem 0xF8000170 32 $(printf '0x%08X' $((0x00100000 | DIVISEUR << 8)))
    fpgautil -b "$D/fpga.bin" | tail -n 1
    printf . >&3  # signe de vie, après le chargement du FPGA
    # 2 cœurs, lots de 8 images, 4 lots en cours. Le programme n'hérite pas du chien de garde.
    "$D/encodeur_fpga" "$D/params_fpga.bin" "$D/tables.bin" "$E" "$S" 2 8 4 3>&- &
else
    # 2 cœurs, lots de 32 images
    "$D/encodeur_cpu" "$D/params_cpu.bin" "$D/tables.bin" "$E" "$S" 2 32 3>&- &
fi
p=$!
ko=0
i=0
# Chaque seconde, pendant 15 minutes au plus : signe de vie, et relevé de la mémoire. On garde la dernière valeur, celle du
# régime établi : au démarrage, la version FPGA occupe brièvement presque toute la mémoire libre, pour y trouver des blocs contigus.
while kill -0 $p 2>/dev/null && [ $i -lt 900 ]; do
    m=$(awk '/VmRSS/ { print $2 }' /proc/$p/status 2>/dev/null)
    ko=${m:-$ko}
    printf . >&3
    sleep 1
    i=$((i + 1))
done
kill -0 $p 2>/dev/null && {
    echo "délai dépassé"
    kill -9 $p
}
wait $p
c=$?  # code de sortie de l'encodeur
[ "$MODE" = fpga ] && devmem 0xF8000004 32 0x767B  # verrouille les registres
printf V >&3                                       # "V" désarme le chien de garde
exec 3>&-
[ $c = 0 ] || arret "l'encodeur s'est arrêté avec le code $c"
echo "memoire_ko=$ko"
