"""Décode les fichiers produits par la carte, mesure la qualité et résume le bench. Appelé par bench.sh.

usage : python outils/bilan.py modele/ft115.pt dossier

Le dossier contient images.bin, puis fpga.ais et fpga.log, et si besoin cpu.ais et cpu.log.
Y ajoute bilan.txt, mesures.csv et avant_apres.png.
"""

import hashlib
import json
import struct
import sys
from concurrent.futures import ProcessPoolExecutor
from multiprocessing import get_context
from pathlib import Path

import numpy as np
import torch
from PIL import Image, ImageDraw, ImageFont

from modele import M, charger  # M : canaux du latent
from aidge_in_space.coding import channel_index, factorized_tables
from aidge_in_space.entropy import decode_symbols

NOMS = {"fpga": "FPGA + 2 coeurs", "cpu": "2 coeurs, sans FPGA"}
BRUT = 64 * 64 * 3  # octets d'une image non compressée
# Résultats de l'équipe, par jeu d'images : empreinte de images.bin, puis de chaque fichier .ais.
ATTENDUS = json.loads(Path(__file__).with_name("attendus.json").read_text(encoding="utf-8"))


def empreinte(chemin):
    """SHA-256 d'un fichier."""
    return hashlib.sha256(Path(chemin).read_bytes()).hexdigest()


def lire(chemin):
    """Flux de chaque image dans un fichier .ais : "AIS1", nombre d'images, longueurs (uint16), flux."""
    d = Path(chemin).read_bytes()
    if d[:4] != b"AIS1":
        raise SystemExit(f"{chemin} n'est pas un fichier .ais")
    (n,) = struct.unpack("<I", d[4:8])
    p = 8 + 2 * n + np.concatenate([[0], np.cumsum(np.frombuffer(d, "<u2", n, 8).astype(int))])
    if p[-1] != len(d):
        raise SystemExit(f"{chemin} est incomplet")
    return [d[a:b] for a, b in zip(p, p[1:])]


def mesures(chemin):
    """Mesures écrites par l'encodeur (ligne JSON), avec la mémoire relevée par carte.sh et l'usage de l'émulateur."""
    r = {}
    for l in Path(chemin).read_text(encoding="utf-8", errors="replace").splitlines():
        if l.startswith('{"tuiles"'):
            r.update(json.loads(l))
        elif l.startswith("memoire_ko="):
            r["memoire_ko"] = int(l.split("=")[1])
        elif l == "emulateur":
            r["emule"] = True
    return r


def latents(a):
    """Décodage entropique d'un groupe de flux. a : (flux, tables). Rend un tableau (n, M, 4, 4) d'entiers."""
    flux, tb = a
    return np.stack([decode_symbols(f, channel_index((1, M, 4, 4)), tb).reshape(M, 4, 4) for f in flux])


def decoder(m, tb, flux):
    """Images décodées (n, 64, 64, 3), en octets. Le décodeur reste en flottant : il tourne au sol."""
    # Le décodage entropique, en Python pur, est l'étape lente : il est réparti sur quatre processus.
    with ProcessPoolExecutor(4, mp_context=get_context("spawn")) as ex:
        q = np.concatenate(list(ex.map(latents, [(flux[i : i + 32], tb) for i in range(0, len(flux), 32)])))
    mediane = m.prior.medians().view(1, M, 1, 1)
    r = []
    for i in range(0, len(q), 32):  # par 32 images, pour limiter la mémoire
        y = torch.from_numpy(q[i : i + 32]).float() + mediane
        r.append((m.g_s(y).clamp(0, 1) * 255).round().numpy().astype(np.uint8).transpose(0, 2, 3, 1))
    return np.concatenate(r)


def planche(images, decodees, psnr, octets, chemin, colonnes=8):
    """Planche originale / décodée, de la moins bonne à la meilleure qualité, répartie sur tout le jeu."""
    o = np.argsort(psnr)
    o = o[np.linspace(0, len(o) - 1, min(colonnes, len(o))).astype(int)]
    c, g, x0 = 192, 14, 130  # côté d'une vignette, espace entre deux, largeur de la légende de gauche
    im = Image.new("RGB", (x0 + len(o) * (c + g), 2 * (c + g) + 70), "white")
    d = ImageDraw.Draw(im)

    def police(t):
        """Police de t points, ou celle de Pillow si aucune n'est installée."""
        for nom in ("DejaVuSans.ttf", "arial.ttf"):
            try:
                return ImageFont.truetype(nom, t)
            except OSError:
                pass
        return ImageFont.load_default()

    for l, nom in enumerate(("Originale", "Décodée")):
        d.text((g, g + l * (c + g) + c // 2 - 10), nom, fill="#111", font=police(18))
    for j, i in enumerate(o):
        x = x0 + j * (c + g)
        for l, a in enumerate((images[i], decodees[i])):
            im.paste(Image.fromarray(a).resize((c, c), Image.NEAREST), (x, g + l * (c + g)))
        d.text((x, g + 2 * (c + g)), f"{psnr[i]:.1f} dB", fill="#111", font=police(18))
        d.text((x, g + 2 * (c + g) + 26), f"{octets[i]} octets, {BRUT / octets[i]:.0f} fois moins", fill="#444", font=police(13))
    im.save(chemin)


def main(modele, dossier):
    """Traite chaque encodeur présent dans le dossier, puis écrit les trois fichiers de résultats."""
    d = Path(dossier)
    images = np.fromfile(d / "images.bin", np.uint8).reshape(-1, 64, 64, 3)
    attendu = next((a for a in ATTENDUS if a["images"] == empreinte(d / "images.bin")), None)
    m = charger(modele)
    tb = factorized_tables(m.prior)  # mêmes tables que sur la carte
    col = {}  # une colonne du tableau par encodeur
    csv = {"image": np.arange(1, len(images) + 1)}
    verdicts = []
    emule = False
    for k in NOMS:
        if not (d / f"{k}.ais").exists():
            continue
        flux, s = lire(d / f"{k}.ais"), mesures(d / f"{k}.log")
        if len(flux) != len(images):
            raise SystemExit(f"{k}.ais contient {len(flux)} images au lieu de {len(images)}")
        emule |= s.get("emule", False)
        dec = decoder(m, tb, flux)
        oc = np.array([len(f) for f in flux])
        # le plancher évite une division par zéro sur une image parfaite
        eq = np.maximum(((dec.astype(float) - images) ** 2).mean((1, 2, 3)), 1e-3)
        psnr = 10 * np.log10(255**2 / eq)
        bpp = oc * 8 / 4096
        csv.update({f"octets_{k}": oc, f"bpp_{k}": bpp.round(4), f"psnr_{k}": psnr.round(3)})
        col[k] = [
            "émulé" if emule else f"{s['ms_moyen']:.1f} ms",
            "émulé" if emule else f"{s['tuiles_par_s']:.0f}",
            "émulé" if emule else f"{50 * s['charge_cpu']:.0f} %",  # charge_cpu vaut 2 quand les deux coeurs sont pleins
            f"{s['memoire_ko'] / 1024:.0f} Mo" if s.get("memoire_ko") else "non relevée",
            f"{bpp.mean():.3f}",
            f"{24 / bpp.mean():.1f} fois moins",
            f"{psnr.mean():.2f} dB",
            f"{100 * (psnr >= 35).mean():.0f} %",
        ]
        if attendu:
            ok = empreinte(d / f"{k}.ais") == attendu[k]
            verdicts.append(f"{'VÉRIFIÉ' if ok else 'DIFFÉRENT'} : {NOMS[k]}, fichier {'identique' if ok else 'différent'} "
                            f"octet par octet {'à' if ok else 'de'} celui de l'équipe")
        if k == "fpga":
            planche(images, dec, psnr, oc, d / "avant_apres.png")
    lignes = ["Temps par image", "Images par seconde", "Charge des 2 coeurs", "Mémoire occupée", "Bits par pixel",
              "Taille du fichier", "Qualité moyenne (PSNR)", "Images à 35 dB ou plus"]
    t = [f"{len(images)} images 64x64" + (f" ({attendu['nom']})" if attendu else ""), ""]
    t.append(f"{'':24}" + "".join(f"{NOMS[k]:>22}" for k in col))
    t += [f"{l:24}" + "".join(f"{v[i]:>22}" for v in col.values()) for i, l in enumerate(lignes)]
    if len(images) < 100 and not emule:
        t += ["", "Trop peu d'images pour mesurer le temps : le FPGA et le processeur n'ont pas assez de travail en parallèle."]
    t += [""] + (verdicts or ["Jeu d'images inconnu : pas de résultat de l'équipe à comparer."])
    if any(v.startswith("DIFF") for v in verdicts):
        t.append("Si c'est le FPGA, réessayer avec une horloge plus lente : DIVISEUR=13 sh bench.sh ...")
    texte = "\n".join(t)
    print("\n" + texte + "\n")
    (d / "bilan.txt").write_text(texte + "\n", encoding="utf-8")
    with open(d / "mesures.csv", "w", encoding="utf-8") as f:
        f.write(",".join(csv) + "\n")
        f.writelines(",".join(map(str, l)) + "\n" for l in zip(*csv.values()))
    if any(v.startswith("DIFF") for v in verdicts):
        raise SystemExit(1)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    main(*sys.argv[1:])
