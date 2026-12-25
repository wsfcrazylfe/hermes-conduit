"""Conduit branding follows the system appearance through the AppIcon assets."""
import json
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]


def code(source):
    """Swift without its comments: a call that's commented out isn't made."""
    source = re.sub(r"/\*.*?\*/", "", source, flags=re.S)
    return re.sub(r"(?<!:)//[^\n]*", "", source)


class AppIconSurfaceTests(unittest.TestCase):
    def test_a_commented_call_is_not_a_call(self):
        source = 'let site = "https://example.com"\n// LoginHeader(style: .a)\n/* LoginHeader(\nstyle: .b) */\nLoginHeader(style: .c) // .d\n'
        self.assertEqual(re.findall(r"style: \.(\w)", code(source)), ["c"])
        self.assertIn("https://example.com", code(source))

    def test_login_and_empty_chat_use_the_adaptive_icon(self):
        views = ROOT / "Conduit/Views"
        login = code((views / "Login/LoginScreens.swift").read_text(encoding="utf-8"))
        chat = code((views / "ChatView.swift").read_text(encoding="utf-8"))
        for style in ("firstLaunch", "welcomeBack"):
            self.assertIn(f"LoginHeader(style: .{style})", login)
        for source, view in ((login, "LoginHeader"), (chat, "EmptyChatState")):
            with self.subTest(view=view):
                body = source.split(f"struct {view}: View {{", 1)[1].split("\n}", 1)[0]
                self.assertRegex(body, r'ConduitAppIconArtwork\(\s*assetName: "AppIconPreview",')

    def test_icon_assets_carry_a_dark_appearance(self):
        assets = ROOT / "Conduit/Resources/Assets.xcassets"
        for name in ("AppIcon.appiconset", "AppIconPreview.imageset"):
            with self.subTest(asset=name):
                folder = assets / name
                contents = json.loads((folder / "Contents.json").read_text(encoding="utf-8"))
                dark = [
                    image for image in contents["images"]
                    if {"appearance": "luminosity", "value": "dark"} in image.get("appearances", [])
                ]
                self.assertEqual(len(dark), 1)
                self.assertTrue((folder / dark[0]["filename"]).is_file())

    def test_widget_mark_carries_a_dark_appearance(self):
        folder = ROOT / "ConduitWidgets/Resources/Assets.xcassets/WidgetMark.imageset"
        contents = json.loads((folder / "Contents.json").read_text(encoding="utf-8"))
        dark = [
            image for image in contents["images"]
            if {"appearance": "luminosity", "value": "dark"} in image.get("appearances", [])
        ]
        self.assertEqual(len(dark), 1)
        self.assertTrue((folder / dark[0]["filename"]).is_file())
        for image in contents["images"]:
            self.assertTrue((folder / image["filename"]).is_file())
