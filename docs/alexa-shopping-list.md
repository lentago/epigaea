# Alexa shopping list

How "Alexa, add milk to my shopping list" ends up on the Home Assistant shopping list (`todo.shopping_list`). The YAML half is [`packages/alexa_shopping_list.yaml`](../packages/alexa_shopping_list.yaml); this page is the half the YAML can't do. Chris directs and reviews this; Claude writes the code.

## How it works

The HA shopping list is the household grocery list. Alexa can't write to it directly: the Alexa Smart Home skill (Nabu Casa) has no to-do domain, so exposing `todo.shopping_list` to Alexa in the UI does nothing for lists. Instead, the core **Alexa Devices** integration brings the Alexa shopping list into HA as a to-do entity, and the package moves each open item from it into `todo.shopping_list`, then removes it from the Alexa list. One-way move, no sync loop.

| You say or do | What happens |
|---|---|
| "Alexa, add milk to my shopping list" | Lands on the Alexa list, then moves to the HA list on the next refresh of the Alexa Devices entity |
| "Alexa, what's on my shopping list?" | Alexa reads its own list, which this package keeps empty, so it reports nothing. Read the list in the HA app instead |
| "Alexa, remove milk from my shopping list" / check it off | Doesn't reach the HA list: the item has already moved. Tick it off in the HA app |
| Add or tick an item in the HA app | Stays in HA only; the Alexa list never sees it |

## Setup (one-time, in the HA UI)

1. **Amazon account on an authenticator app.** Alexa Devices needs an authenticator-app code at sign-in and does not accept SMS codes. If the Amazon account uses SMS for two-step verification, add an authenticator app in Amazon's Login & Security settings first.
2. **Add the integration.** Settings → Devices & services → Add integration → **Alexa Devices**. Sign in with the Amazon account the Echo devices are registered to.
3. **Rename the shopping list entity to `todo.alexa_shopping_list`.** Open the integration's to-do entity for the Shopping list → settings → Entity ID. The package targets that id, so until it exists the automation never fires.
4. **Check it.** Say "Alexa, add a test item to my shopping list". Within a refresh, the item should appear on the HA shopping list and disappear from the Alexa app's list. The automation's trace (Settings → Automations → *Alexa shopping list: move items…*) shows each run.

## Limits

- **Sign-in can lapse.** Alexa Devices uses Amazon's consumer login, not a published API. If Amazon expires the session, HA raises a repair to re-authenticate; until then, voice adds wait on the Alexa list and move over once it's fixed.
- **Refresh timing.** How often Alexa Devices refreshes its to-do entities isn't documented, so the move can lag the voice add.
- **Duplicates.** An item already open on the HA list (same words, any case) isn't added again. Two identical items added to Alexa between refreshes both land.
- **Reading the list aloud** isn't covered. A follow-up could add a script Alexa can trigger that reads `todo.shopping_list` out on an Echo; it would make a speaker talk, so it needs Chris's OK before it runs the first time.
