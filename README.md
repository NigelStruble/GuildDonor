# Guild Donor

Keeps your guild bank's whole history, totals what each member gives and
takes, and turns donations into points on a guild leaderboard. Guild mates
who use Guild Donor share what they've seen, so everyone's history fills
in. For WoW: Forever and Burning Crusade Classic Anniversary.

## Features

- **The whole history, not just the last few lines.** The game's bank log
  only keeps the newest lines of each tab. Guild Donor reads every tab you
  can see, and the money log, each time you open the guild bank, and again a few
  seconds after anyone puts something in or takes something out while it's
  open. Lines are never counted twice, even five identical stacks of linen
  deposited in the same minute.
- **Shared with your guild.** Everyone in the guild who uses Guild Donor swaps
  history in the background, so the bank only needs visiting by someone now
  and then. Lines you read go out to everyone online straight away, and a
  guild mate logging in later catches up on what they missed.
- **Gold and items, in and out.** The **Leaderboard** shows each member's
  points, gold deposited and withdrawn, and how many items they put in and
  took out with what those items are worth in points: this week, this
  month, this season or all time. Hover a member to see how their points
  add up from gold, items and officers; click to see everything they did.
- **Points that reward useful donations.** Gold earns 1 point per gold.
  Items earn points by what they are, their item level and their quality,
  so a flask is worth far more than a stack of linen and grey junk is worth
  nothing. Hover any item to see what it's worth (soulbound and
  account-bound items show nothing, since they can't go in the bank).
  Withdrawals take their points back off, so putting something in and
  taking it out again earns nothing, and a member who takes out more than
  they put in goes below zero (officers can make withdrawals cost less, or
  nothing). Guild-paid repairs don't cost points unless officers decide
  they should.
- **Tiers to climb.** Newcomer, Supporter, Contributor, Benefactor, Patron
  and Pillar of the Guild. Guild Donor tells you when you move up, and how
  far the next tier is.
- **A wish list.** Officers can mark items the guild needs as wanted, with a
  bonus (say, double points) and a goal. The **Wanted** page shows progress
  toward each goal, and item tooltips show the bonus. To add an item, open
  the Wanted page and shift-click the item in your bags or in chat: it goes
  in the Item box. Give it a bonus (and a goal if you like) and click
  **Add / update**. Click a row to change or remove an item. (Shift-clicking
  a stack also opens the game's split-stack box; Guild Donor closes it when
  the item went into one of its boxes.)
- **An organized log.** The **Activity** page lists every line Guild Donor
  knows of, newest first, with its points. Filter by gold or items, search by name
  or item (the X in the box clears it), or click a line to see only that
  member.
- **What's in the bank, from anywhere.** The **Bank** page shows the guild
  bank's gold and items as last read by you or a guild mate. **By tab**
  lays each tab out the way the bank does (a tab nobody has read yet shows
  grey). **Combined** merges stacks into
  one line per item, says which tabs each item is in, and marks the ones
  spread over more than one tab (with a filter to show only those).
  Items members hold for the guild in their own bags are part of it too:
  a **Held** button after the tab buttons lays them out like a tab (click
  one to ask for it on the Held page), and Combined counts them in, with
  "Held" in the Tabs column in blue.
  Both say who put each item in: hover an item, or see the **Deposited by**
  column in Combined (searching for a member's name finds what they put
  in). Hovering an item in the game's own guild bank window shows the
  same list, and any other item tooltip (your bags, a link in chat) says
  how many the guild bank held when last read and who put them in.
- **Items held for the guild.** Something too valuable to leave in the bank
  can stay in a member's own bags and still be the guild's: on the **Held**
  page, shift-click it from your bags and click **Hold it** (or type
  `/donor hold`). Guild mates see what each member holds, in the list and on
  item tooltips, and can click an item to ask for it, with a note. The
  holder is told when the request reaches them, and again after logging in
  while it waits. When they trade or mail the item to whoever asked, Guild
  Donor marks the request given by itself; at a mailbox, **Mail it** on the
  request writes the mail and attaches the item, so all that's left is
  Send. They can also mark it given by hand, or decline it. Whoever asked can cancel, and officers can remove
  a request or take a listing down. A handover counts like the bank: the
  holder earns the item's points as a deposit and whoever asked pays for it
  as a withdrawal, and it shows on the Activity page. Putting a held item in
  the real guild bank takes it off the list (the deposit counts as usual),
  and so does selling or using it.
- **Bank tab permissions are kept.** If the guild closes a tab to some ranks,
  Guild Donor doesn't show that tab's contents or its log lines to members
  of those ranks, and doesn't keep them in their saved data either.
- **Settings.** Checkboxes for every option, on the **Settings** page of the
  window (or right-click the minimap button) and in the game's options
  under AddOns.
- **On the guild bank and the minimap.** A Guild Donor button sits on the
  guild bank window, and another on the minimap (drag it around the edge,
  or hide it with `/donor minimap`). If you use a data broker display,
  Guild Donor also shows your rank and points there.

## For officers

Officers (the guild master and the rank below, by default) get an
**Officer** page, and everything they change reaches every guild mate with
Guild Donor:

- **Points:** points per gold, how much of a withdrawal or a guild-paid
  repair is taken off (all, none or a share), and the tier thresholds.
- **Item values:** set what any item is worth, or set every item seen in the
  bank log to its Auctionator price in one click (if you use Auctionator).
- **Adjust points:** give or take points with a reason, or credit a member
  with gold or items they sent by mail.
- **Void a line:** right-click a line on the Activity page so it counts for
  nothing (say, an officer moving stock around). Right-click again to count
  it again.
- **Seasons:** start a new season and everyone's season points begin at zero;
  all-time totals stay.
- **Members:** leave a member off the leaderboard (a bank alt, say), put them
  back, or reset their points.
- **Taking things back:** the history on the Officer page lists every change;
  right-click one to take it back.
- **Who counts as an officer:** only the guild master can choose which ranks
  count as officers.

Changes are only accepted from members whose guild rank makes them
officers, so nobody else can hand out points.

## Commands

| Command | What it does |
| --- | --- |
| `/donor` | Open or close the window (`/guilddonor` and `/dono` work too, for every command) |
| `/donor status` | What Guild Donor holds and how many guild mates it shares with |
| `/donor sync` | Compare records with guild mates now |
| `/donor bank` | Open the Bank page |
| `/donor held` | Open the Held page: items held for the guild, and requests |
| `/donor hold <item> [count] [note]` | Hold an item from your bags for the guild (`/donor unhold <item>` stops) |
| `/donor settings` | Open the Settings page |
| `/donor tooltip` | Turn the points line on item tooltips on or off |
| `/donor notify` | Turn the messages about your own points on or off |
| `/donor share` | Turn sharing with guild mates on or off |
| `/donor minimap` | Show or hide the minimap button |
| `/donor help` | List the commands |

Officers can also use:

| Command | What it does |
| --- | --- |
| `/donor adjust <name> <points> [reason]` | Give or take points |
| `/donor credit <name> <25g> [reason]` | Credit gold |
| `/donor credit <name> <count> <item> [reason]` | Credit items |
| `/donor value <item> <points>` / `clear` | Set an item's value, or go back to the normal one |
| `/donor wanted <item> <bonus> [goal]` / `off` | Put an item on the wish list, or take it off |
| `/donor season [name]` | Start a new season |
| `/donor exclude <name>` / `include <name>` | Leave a member off the leaderboard, or put them back |
| `/donor resetpoints <name>` | Reset a member's points |
| `/donor set gold\|withdraw\|repair\|tiers <value>` | Change a points setting |
| `/donor prices` | Set every item's value from Auctionator |
| `/donor officers <rank>` | Guild master: the lowest rank that counts as officer (0 is the guild master) |

Names can be given with or without the surname.

## Good to know

- Guild Donor can only record what someone with Guild Donor saw: each
  tab's log keeps only its newest lines, so a very busy tab that nobody opens for a while
  can lose some. Each member also only sees the tabs their rank can view.
- How bank tab permissions are kept: Guild Donor learns which tabs your rank
  may see when you open the guild bank, or from a guild mate of the same
  rank (going by the guild roster). Until then the Bank page shows no tab
  (only what members hold for the guild), and the Activity page shows no
  item lines but your own. If the guild
  changes a rank's tab permissions, Guild Donor follows once someone of that
  rank opens the bank. Points still count every tab, so everyone's
  leaderboard adds up the same.
- What Guild Donor shares goes over the guild's addon channel, which every
  guild mate's game receives. Guild Donor drops what a rank may not see,
  but someone using a tool that shows raw addon messages could still read
  it. That's true of the bank log lines Guild Donor shares for points as
  well.
- Stacks of an item are all alike, so the bank can't say whose a stack
  is. Guild Donor credits the newest deposits of that item until they add
  up to what the bank holds. Anything left over was put in before Guild
  Donor's records start, or moved over from another tab.
- Held items: only the holder's own game can see their bags, trades and
  mail, so a handover is noticed when the holder has Guild Donor running. A
  request reaches the holder when both of you are online, or through an
  officer; a listing reaches guild mates from its holder or an officer.
  Guild mates who aren't officers don't pass on anyone else's, so nobody
  can make up a request or a handover for someone else.
- The bank log only says how many hours ago something happened, so times
  are shown to the hour. Something done in the hour around the start of a
  week, month or season counts toward the new one.
- Two identical deposits within the same hour, one of them seen by one
  guild mate and the other by another, can't always be told apart. In
  testing this miscounted fewer than one line in a thousand, even in a bank
  full of identical stacks.

## License

MIT. See [LICENSE](LICENSE).
