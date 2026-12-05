"""Plan de partitionnement des XCTest et contrôle strict des résultats."""
import argparse
from collections import Counter
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
# Quatre groupes de durées voisines : médianes des durées mesurées en CI (runs 78, 80, 83), chemin critique
# ≈ 4,7 min de tests au lieu de ≈ 9 min. Dans un groupe, XCTest joue les tests par ordre alphabétique :
# testCompanionDance passe avant testCompanionMenu (qui masque le compagnon). Les tests d'encre (quelques
# secondes) rejoignent un groupe au lieu d'occuper une machine macOS à eux seuls. Nouveau test : l'ajouter
# au groupe le plus court.
GROUPS = {
    "compagnon-couvertures": ["testCompanionDance", "testCompanionMenu", "testCoverLabelChoice", "testLongPressSelects",
                              "testNewNotebookSheetDarkMode", "testPasteTextFromOtherApp"],
    "dessin-barre-encre": ["testDrawUndoRedo", "testFloatingBarToggle", "testHighlighterInFloatingBar",
                           "testItemMenuAndFavorite"],
    "mode-cours": ["testLectureModeAndAIPanel", "testLectureNotebookAtCreation", "testNewPageLikePrevious",
                   "testPersistenceAfterRelaunch"],
    "clavier-volets": ["testKeyboardFastTypingNoRollback", "testKeyboardOverflowKeepsEverything",
                       "testKeyboardPageTitleStyle", "testPagesPanelAndSettingsScreens", "testTapOpensNotebook"],
}
INK_GROUP = "dessin-barre-encre"
TEST_PATTERN = re.compile(r"^\s*func (test\w+)\s*\(", re.MULTILINE)


def methods(directory):
    return [
        name
        for path in sorted(directory.rglob("*.swift"))
        for name in TEST_PATTERN.findall(path.read_text(encoding="utf-8"))
    ]


def plan(root=ROOT):
    ui = methods(root / "UITests")
    ink = methods(root / "InkTests")
    assigned = [name for names in GROUPS.values() for name in names]
    if not ui or not ink or Counter(ui) != Counter(assigned) or len(set(assigned)) != len(assigned):
        raise ValueError("Partition UI incomplète ou dupliquée : "
                         f"manquants={Counter(ui) - Counter(assigned)}, "
                         f"en trop={Counter(assigned) - Counter(ui)}")
    if len(set(ink)) != len(ink) or set(ink) & set(ui):
        raise ValueError("Noms de tests d'encre dupliqués : préciser les identifiants.")
    shards = []
    for group, names in GROUPS.items():
        filters = [f"SidenotesUITests/SidenotesUITests/{name}" for name in names]
        expected = list(names)
        if group == INK_GROUP:
            filters.append("SidenotesInkTests")
            expected.extend(ink)
        shards.append({"group": group, "filters": filters, "expected": expected})
    return {"include": shards}


def verify(expected, summary, log):
    # Le résultat de xcodebuild et le décompte xcresult doivent tous deux réussir.
    if not expected or any(summary.get(key) != value for key, value in {
        "totalTestCount": len(expected), "passedTests": len(expected),
        "failedTests": 0, "skippedTests": 0,
    }.items()):
        raise ValueError(f"Résultats incomplets ou non verts : {summary}")
    passed = re.findall(r"Test Case '-\[[^ ]+ (test\w+)\]' passed", log)
    if Counter(passed) != Counter(expected):
        raise ValueError(f"Tests réussis inattendus : {Counter(passed) - Counter(expected)} ; "
                         f"absents : {Counter(expected) - Counter(passed)}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("command", choices=["plan", "verify"])
    parser.add_argument("--expected")
    parser.add_argument("--summary", type=Path)
    parser.add_argument("--log", type=Path)
    args = parser.parse_args()
    if args.command == "plan":
        print(json.dumps(plan(), separators=(",", ":")))
    else:
        verify(json.loads(args.expected), json.loads(args.summary.read_text()),
               args.log.read_text(errors="replace"))
        print("Tous les tests du groupe ont réussi.")


if __name__ == "__main__":
    main()
