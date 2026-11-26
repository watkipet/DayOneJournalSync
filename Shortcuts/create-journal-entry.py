"""Generate the unsigned one-entry workflow for Apple Shortcuts."""
import plistlib
import sys
import uuid
from pathlib import Path

namespace = uuid.UUID("e632ffa8-37e3-4d64-bfe8-3517deab6f6e")


def identifier(name):
    return str(uuid.uuid5(namespace, name)).upper()


def output(action, name):
    return {
        "Type": "ActionOutput",
        "OutputUUID": identifier(action),
        "OutputName": name,
    }


def attachment(value):
    return {"WFSerializationType": "WFTextTokenAttachment", "Value": value}


def text_token(value):
    return {
        "WFSerializationType": "WFTextTokenString",
        "Value": {"string": "\ufffc", "attachmentsByRange": {"{0, 1}": value}},
    }


def action(symbol, label, **params):
    return {
        "WFWorkflowActionIdentifier": symbol,
        "WFWorkflowActionParameters": {"UUID": identifier(label), **params},
    }


def value(key):
    return action(
        "is.workflow.actions.getvalueforkey", key,
        WFDictionaryKey=key,
        WFInput=attachment(output("dictionary", "Dictionary")),
    )


workflow = {
    "WFWorkflowName": "Journal Sync — Create Entry",
    "WFWorkflowMinimumClientVersion": 3010,
    "WFWorkflowMinimumClientVersionString": "3010",
    "WFWorkflowHasOutputFallback": False,
    "WFWorkflowInputContentItemClasses": ["WFGenericFileContentItem"],
    "WFWorkflowOutputContentItemClasses": [],
    "WFWorkflowImportQuestions": [],
    "WFWorkflowTypes": ["WFWorkflowTypeShowInSearch"],
    "WFWorkflowIcon": {
        "WFWorkflowIconStartColor": 3679049983,
        "WFWorkflowIconGlyphNumber": 61440,
    },
    "WFWorkflowActions": [
        action("is.workflow.actions.detect.text", "file-text",
               WFInput=attachment({"Type": "ExtensionInput"})),
        action("is.workflow.actions.detect.dictionary", "dictionary",
               WFInput=attachment(output("file-text", "Text"))),
        *(value(key) for key in ("markdown", "title", "date", "bookmarked")),
        action("is.workflow.actions.getrichtextfrommarkdown", "rich-body",
               WFInput=attachment(output("markdown", "Dictionary Value"))),
        action("is.workflow.actions.detect.date", "entry-date",
               WFInput=attachment(output("date", "Dictionary Value"))),
        action("com.apple.journal.CreateEntryIntent", "create",
               AppIntentDescriptor={
                   "AppIntentIdentifier": "CreateEntryIntent",
                   "BundleIdentifier": "com.apple.journal",
                   "Name": "Journal",
                   "TeamIdentifier": "0000000000",
               },
               OpenWhenRun=False,
               message=attachment(output("rich-body", "Rich Text from Markdown")),
               title=text_token(output("title", "Dictionary Value")),
               entryDate=attachment(output("entry-date", "Dates")),
               entryBookmark=attachment(output("bookmarked", "Dictionary Value")),
               mediaItems=[]),
    ],
}

if __name__ == "__main__":
    Path(sys.argv[1]).write_bytes(plistlib.dumps(workflow, fmt=plistlib.FMT_BINARY))
