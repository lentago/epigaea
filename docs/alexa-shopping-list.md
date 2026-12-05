# Alexa shopping list

The household shopping list lives in Alexa. Home Assistant reads and edits it through the core **Alexa Devices** integration, as `todo.alexa_shopping_list`, and Claude reaches it through HA. Nothing in this repo moves or syncs items: there is one list, and every surface works on it directly. Chris directs and reviews this; Claude writes the code.

Chris chose this on 2026-12-04, replacing the first design ([#632](https://github.com/lentago/epigaea/pull/632)), which kept the list in HA's built-in Shopping List and moved voice adds out of Alexa into it. That design meant Alexa couldn't read the list aloud or check items off. With the list in Alexa, it can.

## Who can do what

| Surface | Read | Add | Check off / remove |
|---|---|---|---|
| Alexa (voice, Alexa app) | Yes, "Alexa, what's on my shopping list?" | Yes | Yes |
| HA app (to-do panel) | Yes | Yes (expected, see below) | Yes (expected) |
| Claude (via HA MCP: `todo.get_items`, `todo.add_item`, `todo.update_item`, `todo.remove_item` on `todo.alexa_shopping_list`) | Yes | Yes (expected) | Yes (expected) |

"Expected": the Alexa Devices docs list shopping, to-do and custom lists as supported to-do entities but don't spell out which item operations HA can do on them. Confirm in step 4 below; if writes from HA fail, HA and Claude are read-only and changes go through Alexa.

## Why not the Nabu Casa Alexa link

The Alexa Smart Home skill behind Nabu Casa has no to-do domain, so exposing a to-do list to Alexa in the UI does nothing, and Amazon no longer lets third-party skills write to the Alexa lists. Alexa Devices goes the other way: it signs in to the Amazon account and brings the Alexa lists into HA.

## Setup (one-time, in the HA UI)

1. **Amazon account on an authenticator app.** Alexa Devices needs an authenticator-app code at sign-in and does not accept SMS codes. If the Amazon account uses SMS for two-step verification, add an authenticator app in Amazon's Login & Security settings first.
2. **Add the integration.** Settings → Devices & services → Add integration → **Alexa Devices**. Sign in with the Amazon account the Echo devices are registered to.
3. **Rename the shopping list entity to `todo.alexa_shopping_list`.** Open the integration's Shopping list to-do entity → settings → Entity ID. A fixed id is what Claude and any later dashboard card point at.
4. **Check writes from HA.** Add a test item in the HA to-do panel, check it shows in the Alexa app, tick it off in HA, and check Alexa sees it done.
5. **Retire the old HA list.** Copy the open items from `todo.shopping_list` (HA's built-in Shopping List) onto the Alexa list, then remove the Shopping List integration (Settings → Devices & services → Shopping list → Delete) so there is only one list. As of 2026-12-05 nothing in this repo, the UI automations, scripts or dashboards references `todo.shopping_list`. Removing the integration deletes its items, so copy first.

## Limits

- **Sign-in can lapse.** Alexa Devices uses Amazon's consumer login, not a published API. If Amazon expires the session, HA raises a repair to re-authenticate; until then HA and Claude can't see the list, though Alexa keeps working.
- **Refresh timing.** How often Alexa Devices refreshes its to-do entities isn't documented, so a voice add can take a while to show in HA.
- **Household lists.** If the Amazon account is in an Alexa Household, check that the list HA shows is the shared one.
