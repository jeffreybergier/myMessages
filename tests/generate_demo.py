#!/usr/bin/env python3
"""Generate intentionally synthetic, reproducible demo data. No service access."""
import json
from pathlib import Path

conversations = [
    (101, "Alex Morgan", 0, [
        (False, "Morning! Is the old PowerBook coming to the café?"),
        (True, "Of course. It still has the best keyboard."),
        (False, "A laptop from 2005, messages from today. I like it."),
        (True, "The Mac at home does the talking. This one keeps a local copy."),
        (False, "So I can still read everything when the Wi-Fi disappears?"),
        (True, "Exactly. Downloaded conversations stay right here."),
        (False, "Perfect. Table by the window, 10:30?"),
        (True, "See you there! ☕"),
    ]),
    (102, "Weekend plans", 2, [
        (False, "Maya: The forecast looks good for Saturday."),
        (True, "Let's take the coastal trail. I'll bring a camera."),
        (False, "Noah: I'll bring lunch. Any requests?"),
        (True, "Something that fits in a backpack!"),
        (False, "Maya: Meet at the station at 9?"),
    ]),
    (103, "Sam Rivera", 1, [
        (False, "The little iMac is back on the network."),
        (True, "Nice! Did the new cable fix it?"),
        (False, "Yes. Sometimes the simplest fix is the right one."),
    ]),
    (104, "旅のメモ", 0, [
        (False, "週末はどこに行きましょうか？"),
        (True, "海を見に行きたいです。"),
        (False, "いいですね！写真も撮りましょう。"),
    ]),
    (105, "Studio", 0, [
        (False, "New mockups are ready for a look."),
        (True, "Keep the interface simple: conversations on the left, messages on the right."),
        (False, "Agreed. Good typography beats extra controls."),
    ]),
    (106, "Long messages", 0, [
        (False, "A longer note to check wrapping on a small screen. Messages should remain readable without horizontal scrolling, whether this is a PowerPC Mac or an older iPhone.\n\nLine breaks stay intact, too."),
        (True, "HTML is text here: <script>alert('not executed')</script> & <b>not markup</b>."),
        (False, ""),
    ]),
]
root = {"chats": [], "histories": []}
for index, (chat_id, name, unread, lines) in enumerate(conversations):
    day = 6 - index
    messages = []
    for number, (outgoing, text) in enumerate(lines):
        rowid = chat_id * 100 + number + 1
        messages.append({
            "id": rowid, "chat_id": chat_id, "guid": f"demo-{rowid}",
            "sender": "You" if outgoing else name,
            "text": text, "is_from_me": outgoing,
            "created_at": f"2026-11-{day:02d}T09:{20 + number * 2:02d}:00Z",
            "attachments": [],
        })
    root["chats"].append({
        "id": chat_id, "display_name": name, "name": name,
        "identifier": f"demo-{chat_id}", "service": "iMessage",
        "last_message_at": messages[-1]["created_at"], "unread_count": unread,
    })
    root["histories"].append({"chat_id": chat_id, "messages": messages})
path = Path(__file__).resolve().parents[1] / "source/shared/Resources/demo.json"
path.write_text(json.dumps(root, ensure_ascii=False, indent=2) + "\n")
print("Generated six synthetic conversations; no service accessed.")
