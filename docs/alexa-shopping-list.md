# Alexa shopping list

The household shopping list lives in Alexa. Home Assistant reads and edits it through the core **Alexa Devices** integration, as `todo.alexa_shopping_list`, and Claude reaches it through HA. Nothing in this repo moves or syncs items: there is one list, and every surface works on it directly. Chris directs and reviews this; Claude writes the code.

Chris chose this on 2026-12-04, replacing the first design ([#632](https://github.com/lentago/epigaea/pull/632)), which kept the list in HA's built-in Shopping List and moved voice adds out of Alexa into it. That design meant Alexa couldn't read the list aloud or check items off. With the list in Alexa, it can.

## Who can do what

| Surface | Read | Add | Check off / remove |
|---|---|---|---|
| Alexa (voice, Alexa app) | Yes, "Alexa, what's on my shopping list?" | Yes | Yes |
| HA app (to-do panel) | Yes | Yes | Yes |
| Claude (through HA MCP: the `ha_get_todo`, `ha_set_todo_item` and `ha_remove_todo_item` tools, or the `todo.*` actions through `ha_call_service`, on `todo.alexa_shopping_list`) | Yes | Yes | Yes |

HA-side writes were checked on 2026-12-05: the entity reports create, update and delete support (`supported_features: 7`), and a test item was added, marked done and removed from HA. Amazon stores items in its own casing, so an item added as "HA write test" reads back as "Ha write test".

## Why not the Nabu Casa Alexa link

The Alexa Smart Home skill behind Nabu Casa has no to-do domain, so exposing a to-do list to Alexa in the UI does nothing, and that skill has no way to read or write the Alexa lists. Whether Amazon still lets a custom skill write to them was not confirmed and isn't needed for this design. Alexa Devices goes the other way: it signs in to the Amazon account and brings the Alexa lists into HA.

## Setup (one-time, in the HA UI)

1. **Amazon account on an authenticator app.** Alexa Devices needs an authenticator-app code at sign-in and does not accept SMS codes. If the Amazon account uses SMS for two-step verification, add an authenticator app in Amazon's Login & Security settings first.
2. **Add the integration.** Settings → Devices & services → Add integration → **Alexa Devices**. Sign in with the Amazon account the Echo devices are registered to.
3. **Rename the shopping list entity to `todo.alexa_shopping_list`.** Open the integration's Shopping list to-do entity → settings → Entity ID. HA names the account device, and every entity id on it, after the Amazon account's email. This repo is public and the 6-hourly `context/` snapshot copies device names and entity ids into it, so rename the device to **Alexa** and swap the email part of each of its entity ids for `alexa_` (for example `select.alexa_default_device`, and `todo.alexa_to_do_list` for the account's to-do list entity, which is a different entity from the shopping list). Two Hubspace entity ids on the same account may also carry the email and are not covered here; see [#636](https://github.com/lentago/epigaea/issues/636). The fixed shopping-list id also gives Claude and any later dashboard card one name to point at. Done live on 2026-12-05 for all 12 entities. The entity registry lives in `.storage/`, not git, so check the rename with `ha_search` (or in `context/entities.json` after the next snapshot) before relying on it.
4. **Check writes from HA.** Add a test item in the HA to-do panel, check it shows in the Alexa app, tick it off in HA, and check Alexa sees it done.
5. **Retire the old HA list.** Copy the open items from `todo.shopping_list` (HA's built-in Shopping List) onto the Alexa list, then remove the Shopping List integration (Settings → Devices & services → Shopping list → Delete) so there is only one list. As of 2026-12-05 nothing in this repo, the UI automations, scripts or dashboards references `todo.shopping_list`. Removing the integration deletes its items, so copy first.

## Where it shows

- **HA to-do panel:** the list is in HA's To-do lists sidebar panel. Its dashboard card was on the Home dashboard (#639), which was retired in #756; the Main dashboard has no shopping card.
- **Wall display:** the brasenia home producer keeps a `shopping` resting pane from the same entity ([lentago/brasenia#151](https://github.com/lentago/brasenia/issues/151)).

## Limits

- **Sign-in can lapse.** Alexa Devices uses Amazon's consumer login, not a published API. If Amazon expires the session, HA raises a repair to re-authenticate; until then HA and Claude can't see the list, though Alexa keeps working.
- **Refresh timing.** Alexa Devices doesn't poll the lists. It reads them once at start-up, and after that Amazon pushes each list change (add, edit, check-off, delete) to HA, so a voice add shows in HA as soon as Amazon sends the event, not on a timer. Writes from HA read the list back at once. This is how the integration's code works in the installed release, 2026.12.0 (`coordinator.py` in `homeassistant/components/alexa_devices`: `sync_todo_list_items` runs only at start-up, `todo_event_handler` applies the pushed events, and the 300 s poll doesn't touch the lists); it isn't in the user docs. If the push connection drops, HA stops seeing changes until it reconnects or the integration reloads.
- **Household lists.** If the Amazon account is in an Alexa Household, check that the list HA shows is the shared one.
