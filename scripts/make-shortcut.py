#!/usr/bin/env python3
"""Makes a Shortcut for the Share list of an iPhone.

An iPhone does not let a web app into that list (WebKit bug 194593), only a Shortcut. It asks for the unit number
and sends every picture that is shared to an address of its own (supabase/functions/share), and the app takes them in.
Everybody gets one of his own, so nobody has to paste anything: some are made ahead and wait in the database till
somebody sets it up (supabase/016_share_box.sql).

    python3 scripts/make-shortcut.py <32 random hex digits> unsigned.shortcut

An iPhone only takes a signed one. On a Mac:
    shortcuts sign --mode anyone --input unsigned.shortcut --output signed.shortcut
Without a Mac, through the website of Shortcuty (it sees what is in the file):
    curl -F file=@unsigned.shortcut -o signed.shortcut https://sign.shortcuty.app/api/v1/sign
Then it goes into app.share_box with the same digits as its id. How many are left: select count(*) from app.share_box
where user_id is null. What was signed in December 2026 can be added to a phone till January 2028; what is on a phone
already goes on after that too. The digits stay out of here: this repository is public.
"""
import plistlib
import sys

NUMBER, SAFE, SENT, LOOP, ALL, LAST = ("A1B0C7E2-5C1D-4E0B-9B62-0D7C3F1E00%02d" % n for n in range(1, 7))
SERVER = "https://fwqqymoewjwtsxfdnxcf.supabase.co/functions/v1/share/"


def made_by(uuid, name):
    return {"Type": "ActionOutput", "OutputUUID": uuid, "OutputName": name}


def variable(value):
    return {"Value": value, "WFSerializationType": "WFTextTokenAttachment"}


def text(before, value):
    """Some words, and after them what is only known when it runs"""
    return {"Value": {"string": before + "\ufffc", "attachmentsByRange": {"{%d, 1}" % len(before): value}}, "WFSerializationType": "WFTextTokenString"}


def action(name, **parameters):
    return {"WFWorkflowActionIdentifier": "is.workflow.actions." + name, "WFWorkflowActionParameters": parameters}


key, out = sys.argv[1:]
if len(key) != 32 or key.strip("0123456789abcdef"):
    sys.exit("The first one has to be 32 hex digits")
shortcut = {
    "WFWorkflowActions": [
        # never quite empty, also when he types nothing
        action("gettext", UUID=NUMBER, WFTextActionText=text("unit ", {"Type": "Ask", "Prompt": "Unit number (or leave it empty)"})),
        action("urlencode", UUID=SAFE, WFEncodeMode="Encode", WFInput=text("", made_by(NUMBER, "Text"))),
        action("repeat.each", GroupingIdentifier=LOOP, WFControlFlowMode=0, WFInput=variable({"Type": "ExtensionInput"})),
        action("downloadurl", UUID=SENT, WFURL=text(SERVER + key + "?q=", made_by(SAFE, "URL Encoded Text")), WFHTTPMethod="POST",
               WFHTTPBodyType="File", WFRequestVariable=variable({"Type": "Variable", "VariableName": "Repeat Item"}), ShowHeaders=False),
        action("repeat.each", GroupingIdentifier=LOOP, UUID=ALL, WFControlFlowMode=2),
        action("getitemfromlist", UUID=LAST, WFInput=variable(made_by(ALL, "Repeat Results")), WFItemSpecifier="Last Item"),
        action("notification", WFNotificationActionTitle="Pictures", WFNotificationActionBody=text("", made_by(LAST, "Item from List")),
               WFNotificationActionSound=False),
    ],
    "WFWorkflowImportQuestions": [],
    "WFWorkflowTypes": ["ActionExtension"],
    "WFWorkflowInputContentItemClasses": ["WFImageContentItem", "WFPhotoMediaContentItem", "WFAVAssetContentItem", "WFGenericFileContentItem"],
    "WFWorkflowNoInputBehavior": {"Name": "WFWorkflowNoInputBehaviorAskForInput", "Parameters": {"ItemClass": "WFPhotoMediaContentItem"}},
    "WFWorkflowOutputContentItemClasses": [],
    "WFWorkflowHasShortcutInputVariables": True,
    "WFWorkflowHasOutputFallback": False,
    "WFWorkflowIcon": {"WFWorkflowIconStartColor": 946986751, "WFWorkflowIconGlyphNumber": 59511},
    "WFWorkflowClientVersion": "2607.1.3",
    "WFWorkflowMinimumClientVersion": 900,
    "WFWorkflowMinimumClientVersionString": "900",
}

with open(out, "wb") as f:
    plistlib.dump(shortcut, f, fmt=plistlib.FMT_BINARY)
