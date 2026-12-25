#!/usr/bin/env python3
"""Makes the Shortcut that stands in the Share list of an iPhone (docs/Responding.shortcut).

An iPhone does not let a web app into that list (WebKit bug 194593), only a Shortcut. This one sends every
picture that is shared to the link of the one who shares it (supabase/functions/share), and his app takes them
in. The link is not in here: the iPhone asks for it when the Shortcut is added (or each time, if it was not
put in then).

    python3 scripts/make-shortcut.py unsigned.shortcut

An iPhone only takes a signed one. On a Mac:
    shortcuts sign --mode anyone --input unsigned.shortcut --output docs/Responding.shortcut
Without a Mac (docs/Responding.shortcut was done this way, on Dec 25, 2026):
    curl -F file=@unsigned.shortcut -o docs/Responding.shortcut https://sign.shortcuty.app/api/v1/sign
The name of the file is the name it gets on the iPhone. The one there now can be added till January 2028, then it
has to be signed again. What is on a phone already goes on.
"""
import plistlib
import sys

LINK, SENT, LOOP, ALL, LAST = ("A1B0C7E2-5C1D-4E0B-9B62-0D7C3F1E00%02d" % n for n in range(1, 6))


def made_by(uuid, name):
    return {"Type": "ActionOutput", "OutputUUID": uuid, "OutputName": name}


def variable(value):
    return {"Value": value, "WFSerializationType": "WFTextTokenAttachment"}


def text(value):
    return {"Value": {"string": "\ufffc", "attachmentsByRange": {"{0, 1}": value}}, "WFSerializationType": "WFTextTokenString"}


def action(name, **parameters):
    return {"WFWorkflowActionIdentifier": "is.workflow.actions." + name, "WFWorkflowActionParameters": parameters}


shortcut = {
    "WFWorkflowActions": [
        action("gettext", UUID=LINK, WFTextActionText=text({"Type": "Ask", "Prompt": "Paste your link here"})),
        action("repeat.each", GroupingIdentifier=LOOP, WFControlFlowMode=0, WFInput=variable({"Type": "ExtensionInput"})),
        action("downloadurl", UUID=SENT, WFURL=text(made_by(LINK, "Text")), WFHTTPMethod="POST", WFHTTPBodyType="File",
               WFRequestVariable=variable({"Type": "Variable", "VariableName": "Repeat Item"}), ShowHeaders=False),
        action("repeat.each", GroupingIdentifier=LOOP, UUID=ALL, WFControlFlowMode=2),
        action("getitemfromlist", UUID=LAST, WFInput=variable(made_by(ALL, "Repeat Results")), WFItemSpecifier="Last Item"),
        action("notification", WFNotificationActionTitle="Pictures", WFNotificationActionBody=text(made_by(LAST, "Item from List")),
               WFNotificationActionSound=False),
    ],
    "WFWorkflowImportQuestions": [{
        "ActionIndex": 0, "Category": "Parameter", "ParameterKey": "WFTextActionText", "DefaultValue": "",
        "Text": "Paste your link here",
    }],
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

with open(sys.argv[1], "wb") as out:
    plistlib.dump(shortcut, out, fmt=plistlib.FMT_BINARY)
