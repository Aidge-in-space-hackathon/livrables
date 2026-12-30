# Compile l'encodeur d'images pour la carte PYNQ-Z2 (ARM Cortex-A9).
#
#   make            compile les deux programmes dans build/ : encodeur_fpga (final) et encodeur_cpu (sans FPGA)
#   make bench      lance bench.sh : IMAGES=dossier CARTE=root@adresse
#   make test       vérifie sans carte, sous émulateur, que le résultat est exact
#   make simulation vérifie le moteur Verilog, cycle par cycle
#   make poids      refait les poids entiers à partir du modèle entraîné
#   make bitstream  refait la configuration du FPGA (FPGA=dossier des outils, voir fpga/README.md)
#   make propre     efface les fichiers produits, sauf resultats/
#
# Autre compilateur : make CC=arm-xilinx-linux-gnueabihf-gcc

ifeq ($(origin CC),default)
CC = arm-linux-gnueabihf-gcc
endif
PYTHON ?= python3
QEMU   ?= qemu-arm-static
IMAGES ?=
CARTE  ?= root@192.168.0.13
FPGA   ?=

# Cortex-A9 avec NEON. -ffast-math autorise les instructions NEON sur les flottants. -static évite de dépendre des
# bibliothèques de la carte.
CFLAGS = -O3 -ffast-math -funroll-loops -mcpu=cortex-a9 -mfpu=neon -mfloat-abi=hard -static -pthread \
         -Wall -Wno-misleading-indentation
LDLIBS = -lm

.DELETE_ON_ERROR:
.PHONY: all bench test simulation poids bitstream propre

all: build/encodeur_fpga build/encodeur_cpu

build:
	mkdir -p build

build/encodeur_fpga: src/encodeur_fpga.c src/codage.h Makefile | build
	$(CC) $(CFLAGS) -o $@ $< $(LDLIBS)

build/encodeur_cpu: src/encodeur_cpu.c src/codage.h Makefile | build
	$(CC) $(CFLAGS) -o $@ $< $(LDLIBS)

# Même source que encodeur_fpga, avec le moteur du FPGA remplacé par un modèle en C : sert aux essais sans carte.
build/encodeur_fpga_emul: src/encodeur_fpga.c src/codage.h Makefile | build
	$(CC) $(CFLAGS) -DEMUL -o $@ $< $(LDLIBS)

bench: all
	PYTHON=$(PYTHON) sh bench.sh "$(IMAGES)" "$(CARTE)"

EX := exemples
test: all build/encodeur_fpga_emul
	@command -v $(QEMU) >/dev/null || { echo "$(QEMU) absent : installer qemu-user-static, ou utiliser Docker (voir README.md)"; exit 1; }
	@# trois découpages en lots : ils ne doivent rien changer au fichier produit
	@for r in "8 1" "3 2" "1 3"; do \
	  $(QEMU) build/encodeur_fpga_emul modele/params_fpga.bin modele/tables.bin $(EX)/images.bin build/test.ais 2 $$r >build/test.log 2>&1 || { cat build/test.log; exit 1; }; \
	  cmp build/test.ais $(EX)/reference_fpga.ais || exit 1; echo "RÉUSSI  encodeur FPGA (moteur simulé), lots $$r"; done
	@$(QEMU) build/encodeur_cpu modele/params_cpu.bin modele/tables.bin $(EX)/images.bin build/test.ais 2 8 >build/test.log 2>&1 || { cat build/test.log; exit 1; }
	@cmp build/test.ais $(EX)/reference_cpu.ais && echo "RÉUSSI  encodeur sans FPGA"

simulation:
	bash fpga/simuler.sh

# Les 8 premières images Kodak servent à régler la quantification.
build/kodak/.complet: outils/kodak.sha256
	mkdir -p build/kodak
	for i in 1 2 3 4 5 6 7 8; do curl -fsSL -o build/kodak/kodim0$$i.png https://r0k.us/graphics/kodak/kodak/kodim0$$i.png || exit 1; done
	cd build/kodak && sha256sum -c ../../outils/kodak.sha256
	touch $@

poids: build/kodak/.complet
	$(PYTHON) outils/exporter.py modele/ft115.pt --cible fpga --kodak build/kodak --sortie build/poids_fpga
	$(PYTHON) outils/exporter.py modele/ft115.pt --cible cpu --kodak build/kodak --sortie build/poids_cpu
	cmp build/poids_fpga/params.bin modele/params_fpga.bin
	cmp build/poids_cpu/params.bin modele/params_cpu.bin
	cmp build/poids_fpga/tables.bin modele/tables.bin
	@echo "Identiques aux fichiers fournis dans modele/."

bitstream:
	@[ -n "$(FPGA)" ] || { echo "Préciser le dossier des outils : make bitstream FPGA=/chemin (voir fpga/README.md)"; exit 1; }
	FPGA=$(abspath $(FPGA)) bash fpga/synthese.sh

propre:
	rm -rf build fpga/sortie fpga/simulation/obj
