# Changelog

## 1.1.0

- **Items held for the guild.** Something too valuable to leave in the guild bank can stay in a member's own bags and still be the guild's. On the new **Held** page, shift-click an item from your bags, give a count and a note if you like, and click **Hold it** (or type `/donor hold <item> [count] [note]`; `/donor unhold <item>` stops). Any member can hold items, and officers can take a listing down.
- **Ask for a held item.** Guild mates see what each member holds on the Held page and on item tooltips ("Held for the guild by"), and click an item to ask for it, with a count and a note. Whoever asked can cancel; the holder can decline; officers can remove a request.
- **Handovers are noticed by themselves.** Trade or mail the item to whoever asked and Guild Donor marks the request given, in part or in full. At a mailbox, **Mail it** on a request writes the mail to them, attaches the item from your bags (split off a bigger stack if need be), and leaves you only Send to click. **Mark given** covers anything handed over another way.
- **Holders are told.** A request that reaches you says so in chat, with a sound, and after logging in Guild Donor lists the requests waiting on you, each once. Whoever asked hears when it is given, declined or removed.
- **Points move when a held item changes hands**, as with the bank: the holder earns it as a deposit, and whoever asked pays for it as a withdrawal. Handovers show on the Activity page as "gave" and "received", and the leaderboard's tooltip counts them. Officers can take a handover back; it then counts for nothing.
- **Held items follow the bags.** Putting a held item in the guild bank takes it off the list (the deposit counts as usual) and closes the requests for it; selling or using one lowers the count to what is left.
- **Held items on the Bank page.** A **Held** button after the tab buttons lays them out like a tab; click one to see it on the Held page. **Combined** counts them in, with "Held" in the Tabs column in blue. They show even before you have opened the guild bank.
- **The tab the guild bank shows is read on Forever.** The game there does not send that tab a second time, so Guild Donor never read it, and a guild with one tab showed nothing. Tabs nobody has read yet now show grey on the Bank page.
- **The note under the Bank page's tabs stays inside the window.**
- Held items are shared only with guild mates using 1.1.0 or later.

## 1.0.0

- First release: the guild bank's whole history kept and shared with guild mates, points and tiers on a leaderboard, a wish list, an organized activity log, the bank's contents by tab or combined (with who put each item in), bank tab permissions kept, officer controls, and settings.
