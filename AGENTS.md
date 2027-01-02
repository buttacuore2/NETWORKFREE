# NETWORKFREE terminal UI

Apply these rules to every new or modified interactive screen across all protocols, including submenus, confirmations and installers.

- Follow ovpn/ports.py. Use yellow headings and separators, a yellow title on dark gray, cyan numbered choices [•1], green active/default values and red [•0] Back or Cancel.
- Put each action on its own line in numeric order. Show the selection prompt separately. Preserve existing numeric shortcuts.
- Keep text meaningful without color. Reset ANSI styling after each label. Keep CLI data, generated profiles, links and configuration free of presentation codes.
- Preserve existing routing and service behavior for presentation-only changes.
