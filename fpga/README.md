# Moteur de calcul du FPGA

Il calcule les quatre convolutions et les sommes des trois GDN de l'encodeur, avec des résultats exacts sur 32 bits.

- 256 multiplications 8x8 par cycle avec 128 DSP, soit deux produits par DSP.
- Lecture et écriture par le port ACP, cohérent avec les caches du processeur : aucune copie entre les deux.
- Ressources : 13 766 LUT (13 %), 10 684 bascules (10 %), 97 RAMB36 (69 %), 128 DSP (58 %).

| Fichier | Rôle |
| :- | :- |
| `moteur.v` | Boucles, mémoires, multiplieurs, accès à la DDR |
| `registres.v` | Registres de commande à `0x43C00000`, même convention que LoCod |
| `top_acp.v` | Liaison avec le processeur de la Zynq |
| `simulation/`, `simuler.sh` | Vérification de toutes les formes de couche avec Verilator |
| `synthese.sh`, `bitstream.sh` | Du Verilog à `fpga.bin`, sans Vivado |
| `fpga.bin` | Configuration du FPGA, prête à charger |
| `correctifs/` | Deux corrections nécessaires de nextpnr-xilinx |

## Simuler

Depuis la racine du dépôt : `make simulation`. La commande doit afficher deux fois `TOUT EXACT`.

## Refaire la configuration du FPGA

Le fichier `fpga.bin` est fourni : cette étape ne sert que si l'on modifie le Verilog. L'image Docker ne contient pas ces outils. Il faut un dossier avec :

| Contenu | Source |
| :- | :- |
| `oss-cad-suite/` (yosys) | <https://github.com/YosysHQ/oss-cad-suite-build> |
| `ox/` : paquet openXC7 0.8.2, extrait (base prjxray) | <https://github.com/openXC7/openXC7-snap> |
| `xc7frames2bit.sh` : script qui lance le programme `xc7frames2bit` du paquet openXC7 | à écrire |
| `nx/b/nextpnr-xilinx` : version 0.8.2, recompilée avec les deux fichiers de `correctifs/` | <https://github.com/openXC7/nextpnr-xilinx> |
| `xc7z020.bin` : base de la puce, faite avec `bbaexport.py --device xc7z020clg400-1` puis `bbasm -l` | outils de nextpnr-xilinx |

Il faut aussi le paquet Python `fasm` : `pip install fasm`.

Puis, depuis la racine : `make bitstream FPGA=/chemin/du/dossier`.

Le nouveau fichier n'est pas identique octet par octet à celui fourni, car le placement dépend de détails du code source. Il faut donc toujours le vérifier : copier `sortie/fpga.bin` à la place de `fpga.bin`, puis lancer `sh bench.sh`, qui compare le résultat au nôtre.

**Ne pas dépasser 100 MHz.** L'outil annonce 117 MHz, mais les résultats sont faux à 111 MHz sur notre carte. Réglage retenu : 90,9 MHz.
