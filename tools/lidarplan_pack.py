#!/usr/bin/env python3
"""Range un scan LidarPlan et prépare sa visionneuse.

Usage :
  python3 lidarplan_pack.py <scan.zip | dossier | scan.json> [--out DOSSIER] [--cible -1.05]
  python3 lidarplan_pack.py --from-mac [--out DOSSIER]     # dernier lidarplan-*.zip des Téléchargements d'un Mac joint par SSH

Variables d'environnement :
  LIDARPLAN_OUT       dossier de sortie par défaut (sinon ~/lidarplan-scans)
  LIDARPLAN_MAC_SSH   commande SSH vers le Mac pour --from-mac, ex. "ssh -p 22 moi@mon-mac.local"

Produit un dossier contenant index.html (la visionneuse) + scan.json + meta.json + preview.png,
prêt à être ouvert dans un navigateur ou publié, et affiche un résumé chiffré.
Python standard uniquement (pas de numpy).
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unicodedata
import zipfile
from datetime import datetime
from pathlib import Path

HERE = Path(__file__).resolve().parent
VIEWER = HERE.parent / "viewer" / "index.html"
DEFAULT_OUT = Path(os.path.expanduser(os.environ.get("LIDARPLAN_OUT", "~/lidarplan-scans")))
MAC_SSH = os.environ.get("LIDARPLAN_MAC_SSH", "")


def slug(text):
    t = unicodedata.normalize("NFKD", text).encode("ascii", "ignore").decode()
    return re.sub(r"[^A-Za-z0-9]+", "-", t).strip("-").lower()[:40] or "scan"


def fetch_from_mac(workdir):
    if not MAC_SSH:
        sys.exit("--from-mac : définis LIDARPLAN_MAC_SSH, ex. LIDARPLAN_MAC_SSH='ssh moi@mon-mac.local'")
    ssh = os.path.expanduser(MAC_SSH).split()
    ls = subprocess.run(ssh + ["ls -t ~/Downloads/lidarplan-*.zip 2>/dev/null | head -1"],
                        capture_output=True, text=True, timeout=30)
    remote = ls.stdout.strip()
    if not remote:
        sys.exit("Aucun lidarplan-*.zip dans ~/Downloads du Mac (AirDrop le .zip depuis l'iPhone d'abord).")
    local = Path(workdir) / Path(remote).name
    with open(local, "wb") as f:
        r = subprocess.run(ssh + [f"cat {json.dumps(remote)}"], stdout=f, timeout=300)
    if r.returncode != 0:
        sys.exit(f"Copie impossible depuis le Mac : {remote}")
    print(f"Récupéré depuis le Mac : {remote}")
    return local


def read_scan(src, workdir):
    """Renvoie (scan_dict, meta_dict_ou_None, dossier_source)."""
    src = Path(src)
    if src.suffix.lower() == ".zip":
        with zipfile.ZipFile(src) as z:
            for name in z.namelist():
                p = Path(name)
                if p.is_absolute() or ".." in p.parts:
                    sys.exit(f"Chemin suspect dans le zip : {name}")
            z.extractall(workdir)
        found = list(Path(workdir).rglob("scan.json"))
        if not found:
            sys.exit("scan.json absent du zip.")
        folder = found[0].parent
    elif src.is_dir():
        folder = src
    else:
        folder = src.parent
    scan = json.loads((folder / "scan.json").read_text(encoding="utf-8"))
    if scan.get("format") != "lidarplan-scan":
        sys.exit("Ce fichier n'est pas un scan LidarPlan.")
    meta_path = folder / "meta.json"
    meta = json.loads(meta_path.read_text(encoding="utf-8")) if meta_path.exists() else None
    return scan, meta, folder


def pct(values, p):
    if not values:
        return float("nan")
    s = sorted(values)
    return s[int((len(s) - 1) * p)]


def summary(scan, meta, cible):
    m = dict(scan["meta"], **(meta or {}))
    F = scan["floor_fields"]
    ix = {n: F.index(n) for n in F}
    rows = scan["floor"]
    cell = m["grid"]["cellSize"]
    floors = [r[ix["floor_y"]] / 1000 for r in rows if not r[ix["wall"]]]
    ref = m.get("referenceY")
    ref_txt = "repère posé dans l'app"
    if ref is None:
        ref = pct(floors, 0.95)
        ref_txt = "sol le plus haut (95 %), pas de repère posé"
    lo, hi = pct(floors, 0.05) - ref, pct(floors, 0.95) - ref
    out = [
        f"Relevé : {m.get('name')} — {m.get('createdAt')} — maille {round(cell * 100)} cm — {m.get('device')}",
        f"Cases du plan : {len(rows)} (dont murs : {sum(1 for r in rows if r[ix['wall']])})",
        f"Sol scanné : {m.get('floorArea', 0):.2f} m² — emprise {m.get('footprintLength', 0):.2f} × {m.get('footprintWidth', 0):.2f} m",
        f"Le 0 = {ref_txt}",
        f"Sol (5–95 %) : {lo:+.3f} à {hi:+.3f} m par rapport au 0 (écart {100 * (hi - lo):.0f} cm)",
    ]
    if m.get("wallArea") is not None:
        out.append(f"Murs et parois captés : {m['wallArea']:.1f} m² (cases de {round(100 * (m.get('wallCell') or 0))} cm, "
                   f"{m.get('wallCellCount', 0)} cases)")
    if m.get("closureDY") is not None:
        dh = m.get("closureDH") or 0
        out.append(f"Contrôle du 0 en fin de scan : {1000 * m['closureDY']:+.0f} mm en hauteur, {1000 * dh:.0f} mm à plat"
                   + (" — dérive > 1 cm : cotes à vérifier au mètre ruban" if max(abs(m['closureDY']), dh) > 0.01 else ""))
    elif m.get("referenceY") is not None:
        out.append("Contrôle du 0 en fin de scan : non fait — dérive inconnue, cotes à vérifier au mètre ruban")
    if scan.get("stakes"):
        # Piquets (format 3) : une ligne par visée [nom, x, y, z, dispersion, t_s], en mm.
        S = scan["stake_fields"]
        si = {n: S.index(n) for n in S}
        par_nom = {}
        for r in scan["stakes"]:
            par_nom.setdefault(r[si["name"]], []).append(r)
        parts = []
        for nom, obs in par_nom.items():
            t = nom
            if m.get("referenceY") is not None:
                t += f" {(obs[-1][si['y']] / 1000 - m['referenceY']) * 100:+.1f} cm"
            if len(obs) > 1:
                d = sum((obs[-1][si[k]] - obs[0][si[k]]) ** 2 for k in ("x", "y", "z")) ** 0.5
                t += f" (revu : {d:.0f} mm)"
            parts.append(t)
        out.append(f"Piquets visés ({len(par_nom)})" + (" — hauteur lue par rapport au 0" if m.get("referenceY") is not None else "")
                   + " : " + " · ".join(parts))
    if hi - lo >= 0.3:
        # Même règle que la visionneuse : cases douteuses écartées (sol à > 15 cm de la médiane des voisines),
        # cases de paroi comptées pour moitié.
        seuil = round(lo / 2 / 0.05) * 0.05
        cible_abs = ref + cible
        a = cell * cell
        by_ik = {(r[ix["i"]], r[ix["k"]]): r for r in rows}

        def douteuse(r):
            if r[ix["wall"]]:
                return False
            nb = sorted(n[ix["floor_y"]] for di in (-1, 0, 1) for dk in (-1, 0, 1) if di or dk
                        for n in [by_ik.get((r[ix["i"]] + di, r[ix["k"]] + dk))] if n and not n[ix["wall"]])
            return len(nb) >= 3 and abs(r[ix["floor_y"]] - nb[len(nb) // 2]) > 150

        zone = [r for r in rows if r[ix["floor_y"]] / 1000 - ref < seuil and not douteuse(r)]
        w = lambda r: 0.5 if r[ix["wall"]] else 1.0
        surf = sum(w(r) for r in zone) * a
        fill = sum(max(0.0, cible_abs - r[ix["floor_y"]] / 1000) * a * w(r) for r in zone)
        dig = sum(max(0.0, r[ix["floor_y"]] / 1000 - cible_abs) * a * w(r) for r in zone)
        out.append(f"Fouille (sol sous {seuil:+.2f} m) : {surf:.2f} m² — gravier jusqu'à {cible:+.2f} m : "
                   f"{fill:.2f} m³ net (hors cases non scannées) — à creuser : {dig:.3f} m³")
    return "\n".join(out), m


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("source", nargs="?", help="scan .zip, dossier du scan ou scan.json")
    ap.add_argument("--from-mac", action="store_true", help="prendre le dernier lidarplan-*.zip des Téléchargements du Mac")
    ap.add_argument("--out", type=Path, default=DEFAULT_OUT, help=f"dossier parent de sortie (défaut {DEFAULT_OUT})")
    ap.add_argument("--cible", type=float, default=-1.05, help="niveau cible du gravier, en m par rapport au 0 (défaut -1,05)")
    args = ap.parse_args()
    if not args.source and not args.from_mac:
        ap.error("donne un fichier ou --from-mac")

    with tempfile.TemporaryDirectory(prefix="lidarplan-") as tmp:
        src = fetch_from_mac(tmp) if args.from_mac else Path(args.source)
        scan, meta, folder = read_scan(src, Path(tmp) / "x")
        text, m = summary(scan, meta, args.cible)
        try:
            stamp = datetime.fromisoformat(m["createdAt"].replace("Z", "+00:00")).strftime("%Y%m%d-%H%M")
        except Exception:
            stamp = datetime.now().strftime("%Y%m%d-%H%M")
        dest = args.out / f"{stamp}-{slug(m.get('name', 'scan'))}"
        dest.mkdir(parents=True, exist_ok=True)
        for name in ("scan.json", "meta.json", "plan.json", "preview.png", "floor.csv", "points.ply", "mesh.obj"):
            if (folder / name).exists():
                shutil.copy2(folder / name, dest / name)
        if src.suffix.lower() == ".zip":
            shutil.copy2(src, dest / src.name)
        shutil.copy2(VIEWER, dest / "index.html")
    print(text)
    print(f"\nDossier prêt : {dest}")
    print("Visionneuse : index.html + scan.json (à publier ensemble).")


if __name__ == "__main__":
    main()
