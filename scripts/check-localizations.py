"""Check critical labels and printf arguments in the main app string catalog."""
import json
import re
import sys
from pathlib import Path

CATALOG = Path(__file__).resolve().parents[1] / "SwiftMesh/Resources/Localizable.xcstrings"
FLOWS = {
    "chat": ["Compare Drafts…", "Your edits", "Saved draft", "Use Saved", "Clear Saved",
             "Keep Mine", "Send message", "Use Shorter Draft", "Shorten Draft…",
             "The draft or radio changed. Close this preview and check the draft."],
    "routing": ["Paths · %@", "Test Route", "Restore Outbound Path", "Clear History",
                "Clear all paths for this radio?", "Clear paths for this contact?",
                "Save route origins for this radio", "Waiting for a location fix.",
                "Ready to save origins · ±%lld m · %lld seconds ago"],
    "restore": ["Replace app data?", "Replace with Backup", "Restore App Backup",
                "Backup password", "Incorrect password or damaged backup.",
                "%@ This replaces the current SwiftMesh app data on this device. "
                "Connected radios will not be changed until you reopen the app."],
    "broker": ["The broker refused the connection (code %u)"],
}

# Compare argument positions even when translators change the word order.
FORMAT = re.compile(r"%(?:(\d+)\$)?[-+#0]*\d*(?:\.\d+)?((?:hh|ll|[hlztj])?[diuoxXfFeEgGaAcCsSp@])")


def signature(value):
    return sorted((int(match[1] or index), match[2]) for index, match in
                  enumerate(FORMAT.finditer(value.replace("%%", "")), 1))


def check(strings, language):
    errors = []
    checked = 0
    for flow, keys in FLOWS.items():
        for key in keys:
            entry = strings.get(key, {}).get("localizations", {}).get(language, {})
            if not entry.get("stringUnit", {}).get("value", "").strip():
                errors.append(f"{language} {flow} missing {key}")
    for key, item in strings.items():
        if item.get("shouldTranslate") is False or item.get("extractionState") == "stale":
            continue
        entry = item.get("localizations", {}).get(language, {})
        # Named plural substitutions and variation dictionaries use separate templates.
        if "stringUnit" not in entry or "substitutions" in entry:
            continue
        source = item.get("localizations", {}).get("en", {}).get("stringUnit", {}).get("value", key)
        if signature(source) != signature(entry["stringUnit"]["value"]):
            errors.append(f"{language} format mismatch {key}")
        checked += 1
    print(f"{language} checked {checked} simple units and {sum(map(len, FLOWS.values()))} required labels")
    return errors


if __name__ == "__main__":
    catalog = json.loads(CATALOG.read_text(encoding="utf-8"))["strings"]
    failures = [error for language in ("es", "fr") for error in check(catalog, language)]
    if failures:
        sys.exit("\n".join(failures))
