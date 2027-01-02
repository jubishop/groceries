---
status: current
---

# Product brief

Groceries is a native iPhone app that lets one household share one grocery
list. Each phone keeps a full copy of it, so it works without signal, and
edits sync between phones through a small server. Its users are the owner and
the second household member, and it has no plan to go public. The
[architecture](architecture.md) records how it is built, and
[jubishop/groceries#1](https://github.com/jubishop/groceries/issues/1) tracks
v1.

The owner made every decision below on 2026-12-16, in a design interview and
then in simplifying the product the same day, except those marked as the
agent's. Where the reason was the agent's recommendation, the owner accepted
it.

## Accepted decisions

### Native iPhone app on TestFlight — 2026-12-16

**Decision:** Groceries is a native iPhone app, portrait only, distributed
only through an internal TestFlight group for the foreseeable future.

**Why:** The owner wants each household member to have a copy on their
iPhone and has no plan to take the app public. An internal group gets each
build as soon as Apple finishes processing it, with no Beta App Review, and
the second household member needs only an Apple Account with two-factor
authentication, not a paid developer membership. The owner gave no separate
reason for portrait only; Screenr's iPhone app is portrait only too.

### One household, no sign-in — 2026-12-16

**Decision:** Groceries has no accounts or sign-in, and the whole server is one
household. Since 2026-12-25 that household is exactly two people, the owner and
the second household member. A new phone asks which of the two is using it, and
each is the same person on every phone they use, with the same purchases,
visits, and credit:

- **First launch** offers the two names and nothing to type. Choosing one opens
  the list and starts the first sync.
- **Names are fixed in each build,** and nobody edits them. This public
  repository holds neither, so a release takes them from
  [the owner's Mac](ios-app.md#members-names).
- **Settings changes who uses the phone,** to correct a wrong tap. What was
  added, bought, or visited before the change stays the other member's.
- **Nobody else syncs:** the server refuses any member but the two.
- **A phone in use when this shipped** kept its member, its data, and its unsent
  edits, without a question, if that member was one of the two. Any other phone
  asks.

**Why:** Nobody untrusted will get a copy of the app, so the owner wants only a
name. The [app key](architecture.md#app-key-gate--2026-12-16) keeps other
clients off the server. At first each person typed a name at first launch,
which made a new member, so reinstalling the app or installing it on another
phone made a third person with none of the first one's history. Groceries was
only ever meant for two.
[jubishop/groceries#152](https://github.com/jubishop/groceries/issues/152)
records the change.

### One household list — 2026-12-16

**Decision:** The household has exactly one list, and nobody creates,
renames, reorders, or deletes lists. The app opens straight to it, and it
remembers [the order of its entries](#arranging-the-list--2026-12-24).

**Why:** The owner simplified the product, giving no further reason. This
replaces the design interview's many named lists, editable sections per list,
section order per store, item memory per list, and section suggestions from
Apple Intelligence: the list has no sections, Unsorted group, or section
orders. Nothing had shipped, so the model was replaced in place, as
[jubishop/groceries#25](https://github.com/jubishop/groceries/issues/25)
records.

### Household stores and store views — 2026-12-16

**Decision:** The household defines stores, each with a name, one address,
and a setting for whether its view includes items with no store. Anyone can
add, edit, or delete a store, and deleting one removes it from every item.
Each remembered item can be marked with the stores that carry it. A picker on
the list switches between
[the Main List](#what-the-main-list-shows--2027-01-01) and each store's view,
which shows the items marked with that store, and the items with no store when
its setting includes them. The cart is
[the same in every view](#in-cart-and-clear-cart--2026-12-16). A new item added
in a store's view is marked with that store, while an item the household
remembers keeps its own stores. The address is optional, chosen from an Apple
Maps search that also gives its coordinates; a new store's view includes items
with no store; and each phone remembers the last view picked (all three agent).

In the picker's menu, the Main List sits alone above the stores, and the Main
List's icon marks each store whose view includes items with no store. Store
Details, last, opens the Stores screen (all 2026-12-24). At the accessibility
text sizes, where iOS shows no icons in a menu, words under the store's name
mark it instead (agent).

**Why:** Shopping at one store, the owner wants to see only what that store
carries. The owner first chose stores per list, then household stores the
same day. The mark says which views include items with no store without opening
each store's page; the owner chose it over an icon on every store and over a
line of text under the name. The address lets the phone tell
[which store it is in](#the-store-the-phone-is-in--2026-12-22); the owner gave
no separate reason for the setting.
[jubishop/groceries#9](https://github.com/jubishop/groceries/issues/9)
builds the store screens and views.

### What the Main List shows — 2027-01-01

**Decision:** The Main List shows the items with no store, and those marked with
at least one store whose Show Items with No Store setting is on. An item only
for stores with the setting off, such as a warehouse club, shows only in their
views. An item for both kinds of store shows on the Main List as usual. While
the Main List shows, the screen's title is Groceries.

Adding an item there that it leaves out, such as one the household remembers as
sold only at the club, keeps the item's stores. A note under Add Item names each
store whose list it went on, such as "Cat food was added to the Corner Market
and Hilltop Bakery lists." [The cart](#in-cart-and-clear-cart--2026-12-16) is
the same there as in every view. The rest is the agent's:

- **Items with no store always show,** even when no store has the setting on.
  Deleted stores don't count, so an item left with none shows.
- **The other notes:** "Cat food is already on the Corner Market list." when it
  was there, and "Cat food is back on the Corner Market list." when it is moved
  back from the cart.
- **The setting explains itself:** a line under it says that it also puts the
  store's items on the Main List, and has the two learn the order of items from
  each other.
- **Order:** an entry that the Main List leaves out has no place in
  [its order](#arranging-the-list--2026-12-24), and a drag there teaches only
  the entries shown. What drags and trips have taught stays, for when the item
  shows there again.
- **Siri** still says only that an item was added or already on the list.

**Why:** The owner keeps one store's shopping apart by turning its setting off,
and expects an item added in its view to show only there. At first this view
showed every entry and was named All, which stopped being true once it left some
out.
[jubishop/groceries#210](https://github.com/jubishop/groceries/issues/210)
records the decisions.

### Address search around the person — 2026-12-21

**Decision:** A store's address search looks around the phone's current
location first and lists the nearest places first, each with its distance. A
name typed with a neighborhood, such as "Trader Joe's Ballard", lists the store
there first instead, as
[jubishop/groceries#67](https://github.com/jubishop/groceries/issues/67) asked.
When the phone can't tell where it is, the search centers on the household's
stores that have addresses, or else on nowhere in particular (agent). The
location this finds goes only to Apple Maps, as the area to search (agent). The
[record of use](#a-record-of-use--2026-12-24) holds what was typed, and where the
app last found the phone while looking for its store. The app needs
[the permission for it](#precise-location-is-required--2026-12-24) before the
search can open.

**Why:** The owner searched "PCC" from West Seattle and got five stores, none
of them theirs, until they typed the neighborhood. The
[app guide](ios-app.md#store-address-search) says how the search finds a store
from a short name.

### The store the phone is in — 2026-12-22

**Decision:** In one of the household's stores, the list shows that store's
view, and once the phone leaves, the Main List. This is
[always on](#precise-location-is-required--2026-12-24). The rest is the agent's:

- **While the app is open:** it finds the store on launch, on returning to the
  app, and every half minute, and never in the background.
- **A view picked by hand wins:** it stays until the phone leaves the store it
  is in or comes to another, even if the app closes meanwhile. A rough location
  indoors doesn't count as either.
- **Never mid-tap:** the view doesn't change while someone touches the list or
  types in it, or for 5 seconds after.
- **Neighbors:** where two stores' regions overlap, the phone is in the nearer,
  unless the person picked the other's view.
- **Privacy:** the phone compares its location with the stores' addresses
  itself. The other phone gets only the store that a check-off names, for the
  [route](#the-route-through-each-store--2026-12-21), and once a day for each
  store, that the phone was found there and when, for the
  [visits](#visits-to-each-store--2026-12-24). The household's server keeps the
  location itself with [what people do](#a-record-of-use--2026-12-24). None of it
  is logged or reported to Sentry.

**Why:** The owner wanted this eventually (2026-12-16), and
[jubishop/groceries#26](https://github.com/jubishop/groceries/issues/26)
records the agent's decisions. The view matters only while the app is open, so
nothing needs a background wake-up. The [app guide](ios-app.md#the-store-the-phone-is-in)
says how the phone finds the store.

### Precise location is required — 2026-12-24

**Decision:** Finding the store the phone is in is always on, with no switch.
Until a phone allows its precise location, a full screen that says how to allow
it replaces the list. The rest is the agent's:

- **Only the permission counts:** a phone that can't tell where it is or takes
  long to, one in no store, and a store without an address never hide the list.
- **What the screen offers:** Allow Location while iOS can still ask, as on a
  new phone or once Allow Once has lapsed, and otherwise a button to iOS
  Settings. It says whether the location itself or Precise Location is missing.
- **When it shows:** once a new phone knows who uses it, and whenever the app
  opens or returns without the permission, until the permission is there. The
  required-update screen comes before it.
- **What works behind it:** sync, and adding items with Siri.
- **When In Use is enough:** the app never asks for Always.

**Why:** At the time, a store's view learned its
[route](#the-route-through-each-store--2026-12-21) only from phones that knew
which store they were in, and nothing outside Settings said when a switch or a
permission had stopped that. The owner chose this over a notice below a list
that stays usable, knowing that a permission change then hides the list, even in
a store, until it is undone. It replaces a Settings switch that was off until
turned on, and an address search that worked without the permission.
[jubishop/groceries#116](https://github.com/jubishop/groceries/issues/116)
records the decisions.

### The route through each store — 2026-12-21

**Decision:** A store's view shows its entries in the order the household
usually picks them up there, learned from the order they are tapped into the
cart. There are no sections or aisles, and nothing to set up. Dragging an entry
[corrects the route](#arranging-the-list--2026-12-24). The owner decided six
more things on 2026-12-24:

- **Tap order always counts,** however quickly one tap follows the last.
- **A tap in a store's view teaches that store's route,** wherever the phone is.
- **A tap on the Main List counts for the store the phone was last in,** through
  the end of the next day, unless the phone comes to another store. The list
  still goes back to the Main List as the phone leaves.
- **Clear cart counts wherever it is tapped,** and changes nothing about which
  store a trip teaches.
- **Who taps doesn't matter to the route.** A trip is everything the household
  tapped into the cart for one store, in the order of the taps' times, across
  both members.
- **A trip ends after more than two hours without a tap** by either member for
  that store. It can last longer than that in all, as long as the taps keep
  coming.

The rest is the agent's:

- **Which store a tap teaches:** in a store's view, that store, at once, even
  while the phone is in another or has just left one. On the Main List, the
  store the phone [is in](#the-store-the-phone-is-in--2026-12-22) or was last
  in, or none. A tap on the Main List before the app has found the phone counts
  for the store found next only when it must have been made there, so one made
  at home or on the way there counts for the store before, if any.
- **How long the last store counts:** through the end of the day after the last
  look that found the phone there, by the phone's calendar, even if the app
  closes meanwhile. Coming to another store ends that for good. A store where
  the app wasn't open doesn't count, since it never looks in the background.
- **Each phone goes by its own visits,** so a tap on the Main List on a phone
  that wasn't at the store names none.
- **One shared walk is one trip,** both in deciding the usual order and in how
  earlier trips fade. The two phones' times are compared as recorded, since
  iPhones set their clocks automatically.
- **What usually happens wins:** recent trips count more, and one odd trip
  among several changes nothing. Where trips contradict each other about several
  items, the surest pairs win. Items whose order is unclear, as when trips went
  both ways, and items never picked up in that store go
  [where the Main List has them](#arranging-the-list--2026-12-24) in a store
  that is part of the Main List. In any other store, the first stay in the order
  they were added, and the second come last.
- **It holds still during a trip:** the order changes only once Clear cart runs,
  or as the view opens with none of its own items in the cart, even if the app is
  closed meanwhile. Another store's cart doesn't hold it. An item added during a
  trip takes its place on the route without moving the others.
- **Everything else keeps its order:** the In cart group and Remembered items.
  Purchases from before this shipped name no store, so they teach nothing.

**Why:** The order entries were added in matches no store's layout, and the
owner chose learning it over arranging items by hand, which now only corrects
it. At first, only taps made in the store counted, and those within two seconds
of each other had no order, since items were often checked off afterward in no
useful order. The household now means to check them off in the order it picked
them up, sometimes all at once while in line to leave, and sometimes afterward.
The accepted cost is that a batch checked off in no useful order teaches a
wrong one until later trips outweigh it.

A tap on the Main List away from a store first named none, so most of those made
at home after a trip taught nothing. Someone may also open the app in the store
only to read the list, and check everything off that evening or the next day.
The owner chose this over keeping the store's view up after leaving, which would
mark each new item added meanwhile with that store. The accepted cost is that a
tap on the Main List in that time for something bought elsewhere counts as
bought at that store, as it already does while in the store.

At first, too, two items were compared only when one member tapped both on one
trip, which kept the route right when the members split up. They don't: they
shop together with one cart, and either may tap an item, so the rule only threw
away the order between one member's items and the other's. The accepted costs are
that items one member checks off after the other's walk count as picked up last,
and that if the members ever split up, or visit the same store within two hours
of each other, their taps mix by time into one trip.

[jubishop/groceries#58](https://github.com/jubishop/groceries/issues/58),
[jubishop/groceries#119](https://github.com/jubishop/groceries/issues/119),
[jubishop/groceries#120](https://github.com/jubishop/groceries/issues/120), and
[jubishop/groceries#121](https://github.com/jubishop/groceries/issues/121)
record the decisions, and the
[app guide](ios-app.md#the-route-through-a-store) says how the app learns the
route.

### Arranging the list — 2026-12-24

**Decision:** Long pressing an entry on the list and dragging it moves it, on
the Main List and in every store's view. The Main List remembers an order of its
own, as each store has its [route](#the-route-through-each-store--2026-12-21),
and drags teach both, so an item needs placing about once. A store whose view
includes the items with no store is **part of the Main List**, and shares what
it learns with it. The owner decided the rest of this list:

- **Check-offs are the main teacher.** Drags correct what they taught rather
  than outlast it.
- **Each store keeps its own order.** Trips there and drags in its own view
  teach it, and nothing learned at one store changes another.
- **A drag in a store's view wins at once,** however many earlier trips say
  otherwise. Later trips still count, so one odd trip changes nothing, but
  picking the items up the other way time after time changes the route back.
- **The Main List remembers where each item goes,** so one added again returns
  to its place, and only one the Main List doesn't know goes at the end. Drags
  on the Main List teach it, and so do trips to the stores that are part of it.
- **Where those stores disagree, the Main List follows the one the household
  shops most.** The others only fill in what its trips leave open.
- **A drag on the Main List carries into the stores that are part of it,** for
  the dragged item only: it goes right after the item it was put under, and
  everything else keeps that store's order.
- **A trip that follows a store's own list never ends a drag on the Main List,**
  even where the Main List's order differs. Only one that picks the item up out
  of its place on that list does.
- **A store that isn't part of the Main List** takes nothing from it and teaches
  it nothing.

The rest is the agent's:

- **How long a drag on the Main List holds in a store:** until a trip there
  picks up the item and another against the order of the store's view, even if
  the item is cleared and added again meanwhile. Two items picked up in that
  order teach the store's route as a drag there would.
- **What a drag counts for:** it sets aside what earlier trips say of the item
  and each other one shown, and counts as two trips, so it takes three later
  trips to turn it around.
- **Which store the Main List follows:** the one with the most trips, recent
  ones counting more. Another takes over once its trips count half as much
  again, so alternating between two stores doesn't switch the Main List back and
  forth.
- **The latest drag wins** on both phones. One in a store's view changes neither
  the Main List nor another store, and replaces the place an earlier one on the
  Main List gave the item there.
- **The Main List holds still during a trip** as the stores' views do. The Main
  List shows the other phone's drag at once, and a store's view the next time it
  opens, even with items in the cart.
- **No undo:** a drag moves one item, so dragging it back fixes a mistake.
- **The In cart group can't be rearranged.** An entry moved back to the list
  returns to its place.
- **VoiceOver** offers to move an entry up, down, to the top, or to the bottom.

**Why:** One member nearly always adds items on the Main List, arranges them
there, and wants that order at the store. In the order they were added, they
would have to rearrange it every week. The learned route also couldn't place an
item never picked up in a store, and took several trips to unlearn a wrong
order. What matters most in the long run is a new item, which someone drags from
the bottom of the Main List to where it belongs while planning, and which has to
hold that place through the first trip with it.

The owner chose following the store shopped most over counting every store's
trips alike, which can leave the Main List matching no store. In a simulation of
40 trips to two stores with unrelated layouts, the Main List then matched its
closest store in 94 to 96 percent of pairs rather than 76 to 92, and fewer pairs
swapped after each trip. The accepted cost is that where that store has few
trips with two items, those outweigh many at another store.

[jubishop/groceries#117](https://github.com/jubishop/groceries/issues/117)
records the decisions, which replace the earlier ones that the list had nothing
to drag and that the Main List kept the order entries were added in. The
[app guide](ios-app.md#the-order-of-the-list) says how the app works the orders
out.

### Household item memory — 2026-12-16

**Decision:** The household remembers each item it has added, by name. An item
needs only its name; its note, photo, and stores are optional and belong to
it, as its clip art does, so adding it again brings them back. The Remembered
items screen edits or forgets any of them. Forgetting an item drops it from
Remembered items and suggestions and clears its note, photo, and stores, but
keeps its purchases, so adding the name again brings its history back. It
keeps its clip art too, which still suits the name (agent, 2026-12-21).

**Why:** With one list, memory per list becomes the household-wide memory the
agent first recommended. The owner decided that the note and photo belong to
the remembered item rather than to one entry.

### Adding items — 2026-12-16

**Decision:** Typing a name and pressing Return adds it at once, with
suggestions from remembered items as the name is typed. A details button
beside the name field opens a form for the name, image, note, and stores,
which adds the item with them. Tapping any entry edits its item's details.

Pressing Return always closes the keyboard, even when it adds nothing because
the field is empty or the name is too long, which leaves the text there. Tapping
a suggestion closes it too. So each item added in a row takes a tap on the field
first, where the keyboard once stayed for the next item (owner, 2026-12-29).

**Why:** The owner gave no reason beyond the decision. Suggestions rank items
by how often they were bought, then by name (agent), so staples come first.
Return is the obvious way to put away a keyboard that covers half the list.

### An image for every item — 2026-12-16

**Decision:** The list, Remembered items, and an item's details show its photo
when it has one, and clip art otherwise, from a [set](clip-art/README.md) of
drawings rather than emoji. When an item is first added, Apple's on-device
model picks the drawing that best matches its name. Without a confident match,
the item shows a grocery bag, as it does without Apple Intelligence unless its
name is exactly a drawing's name or synonym, such as "Milk" (agent). Its
details suggest the model's top few picks and offer the whole set to search. An
item has at most one photo, from the camera or the photo library, which goes
through a square crop that opens centered, so Done takes it as it is. Removing
the photo shows the clip art again. Pantry Dates shares the set, by the owner's
decision of 2026-12-22. When a release changes the set, the model picks again for
every item whose drawing nobody chose (owner, 2026-12-24). One with no match in
the new set keeps its drawing, as in Pantry Dates (agent).

**Why:** The owner wants every item to have an image, and emoji cover too few
foods. All art comes from one set so it shares one style (agent), and sharing
it makes the same food look the same in both apps. Web image
search is shelved, as
[jubishop/groceries#27](https://github.com/jubishop/groceries/issues/27)
records.

**Agent's choices, 2026-12-21:** a phone also picks art for items that have
none, such as those added before items had art or on a phone without Apple
Intelligence. A rename keeps a drawing a person chose, while one the model
picked gives way to a pick for the new name.

### Purchase history — 2026-12-16

**Decision:** Groceries keeps every purchase of each item: who bought it and
when, who had added it and when (owner, 2026-12-24), and the store when its
check-off named one. A purchase is recorded when Clear cart clears the item,
crediting whoever moved it into the cart, at the time they did. Items left in
the cart don't count until it is cleared, and an add that ends without a
purchase, as by Remove, isn't recorded. Each remembered item's row shows when
it was last bought and by whom, such as "Last bought Dec 12 by Sam". Its
details show how many times it was bought, the typical gap between purchases,
such as "About every 9 days", and every purchase, newest first.

Each purchase there takes two lines, for who added the item and who checked it
off, each with [when](#who-added-each-entry-and-when--2026-12-16). When both were
on one day, the second line shows only its time (owner, 2026-12-30):

```text
Added by Sam              Yesterday, 9:12 PM
Checked off by Alex           Today, 5:48 PM

Added by Sam                 Dec 19, 9:03 AM
Checked off by Sam                   6:10 PM
```

The rest is the agent's:

- **The same day** is by the phone's calendar, as the days shown are.
- **Without a recorded add,** a purchase shows only its "Checked off by" line.
  Those from before adds were recorded have none, except an item's latest, whose
  cleared entry still held it.
- **Remembered items** keeps the day alone, since the time is in the details.

**Why:** The owner wants to see when each item was last bought, how often,
who buys it, and who added it. The typical gap is the median of the gaps
between purchases (agent), so one long gap doesn't skew it. At first, a purchase
showed only days, and one line when both were on one day, which had no room for
two times.
[jubishop/groceries#123](https://github.com/jubishop/groceries/issues/123)
records the decisions about adds, and
[jubishop/groceries#204](https://github.com/jubishop/groceries/issues/204) those
about times.

### Visits to each store — 2026-12-24

**Decision:** A store's page, which Store Details leads to, lists the
household's visits there, newest first, below how many there were and how often.
Each shows [when](#who-added-each-entry-and-when--2026-12-16) the household
arrived, who went, and how many items were bought, and opens to list them. The
owner decided six more things, the last two on 2026-12-30:

- **Opening the app in a store is a visit,** whether or not anything is checked
  off.
- **Who went** is whoever's phone the app found in the store that day. Checking
  items off doesn't show that someone was there, since that also happens at
  home.
- **Items checked off later join the visit** through the end of the next day.
- **The list is on the store's page,** rather than on a screen of its own.
- **A visit's time is its arrival:** when the app first found either member's
  phone in the store that day. It shows no departure, nor when Clear cart ran.
- **Two trips to a store on one day are one visit,** with the first arrival's
  time. Each item's own time tells the trips apart.

The rest is the agent's:

- **Days** go by the phone's calendar, as an item's history does.
- **Which visit a purchase joins:** of the purchases naming the store, each
  joins the store's last visit before its check-off, if that was the same day or
  the day before. Otherwise it joins one later the same day. One with neither
  joins no visit, and still shows in its item's history.
- **A tap just before the app finds the phone** joins the visit that then
  starts, even after one the day before: a check-off up to five minutes before
  its member's phone is first found there that day. Otherwise, someone who shops
  two days in a row would see the second day's first items under the first. One
  made on a day that already has a visit stays with it, as when someone shops
  past midnight.
- **Items appear once Clear cart runs,** since that records the purchases. Until
  then, and when nothing was bought, the visit says "No items" and doesn't open.
- **An opened visit** is titled with its day and time. It lists each item's
  image and name, who checked it off, and at what time, in the order they were
  checked off. One checked off on another day than the visit shows that day too,
  since a time alone would read as the visit's day. Tapping an item opens its
  details. Edits to the store that aren't saved yet stay in its form meanwhile.
- **Each item shows once,** even if checked off twice for that visit, by whoever
  did first. A renamed item shows under its present name. A forgotten one keeps
  its name and clip art, but doesn't open.
- **Names:** each shows once, in alphabetical order.
- **The two lines on top** match an item's: "Not visited yet", "Visited once",
  or "Visited 14 times", then the median gap between visits, such as "About
  every 7 days".
- **Trips from before this shipped** show too, by whoever checked items off,
  since for most of that time a check-off named a store only when the phone was
  in it. Purchases from before stores had
  [routes](#the-route-through-each-store--2026-12-21) name none, so they can't.
- **Deleting a store** ends its history, since its page goes with it.

**Why:** The owner wants to see when the household visited each store, who went,
and what it bought each time. For that, phones now sync which store they were
found in, which the owner chose over tracking them in the background. Visits read
only that, not the locations in the
[record of use](#a-record-of-use--2026-12-24). Someone may
open the app in the store only to read the list, and check everything off at
home, so neither depends on the other.

An arrival is the time of a visit because Clear cart's would be wrong whenever
the cart is cleared at home or late, and a visit with nothing bought has none.

The accepted costs are that opening the app while passing within about 150
meters of a store counts as a visit, as it already switches the list to the
store's view, and that someone who doesn't open the app in the store, or closes
it before it finds the phone, isn't listed. An arrival is also as late as the
first time someone opens the app in the store, and for a trip from before
arrivals were recorded, it is the first check-off.
[jubishop/groceries#125](https://github.com/jubishop/groceries/issues/125) and
[jubishop/groceries#204](https://github.com/jubishop/groceries/issues/204)
record the decisions, and the [app guide](ios-app.md#visits-to-a-store) says how
the app works the visits out.

### Who added each entry, and when — 2026-12-16

**Decision:** Each entry on the list shows who added it, and the day and time it
was added (owner, 2026-12-30), such as "Sam · Today, 8:15 AM". In the cart it
shows [who checked it off](#in-cart-and-clear-cart--2026-12-16) instead.

Every time in the app reads that way (agent): the day as Today, Yesterday, or a
date, with its year when that isn't this one, then the hour and minute, in the
phone's time zone and its 12- or 24-hour setting.

**Why:** The owner wants the specific time that an item was added and checked
off and that a store was visited, not only the day. The records already held
those, so past ones show their times too.
[jubishop/groceries#204](https://github.com/jubishop/groceries/issues/204)
records the decisions.

### In cart and Clear cart — 2026-12-16

**Decision:** The circle beside an entry moves it to a collapsed In cart
group. Clear cart removes the entries there, records their purchases, and the
household still remembers their items. Swiping an entry, on the list or in the
cart, offers Remove, which takes it off without recording a purchase or asking
first (agent, 2026-12-21).

The household has one cart, the same in every view (owner, 2027-01-01). In cart
lists every checked-off entry, whichever view the list shows, under the name of
the store it was bought at, and Clear cart clears all of it from any view. Each
purchase still records its own check-off's member, time, and store. The rest is
the agent's:

- **The store is the one the check-off names,** not the stores the item is marked
  with: the store whose view it was tapped in, or on the Main List, the one the
  phone [was in or last in](#the-route-through-each-store--2026-12-21).
- **No Store comes last.** It holds check-offs that name no store or a deleted
  one, and those still waiting for the phone to be found, which move to their
  store once it is settled.
- **Order:** stores by name, as in the store menu, and the entries in each by
  when they were added.
- **Headings show even for one store,** but not when every entry would be under
  No Store, as in a household without any.
- **Moving an entry back** to a list that the view doesn't show says so, with the
  notice that adding one there gives, or on the Main List,
  [one of its own](#what-the-main-list-shows--2027-01-01).
- **That notice is in a bar fixed to the bottom of the screen,** above the one
  that says the phone is offline, since In cart can be far below the add field,
  where the notices from adding show. VoiceOver announces it. It goes once it
  stops being true, the view changes, or the person edits the add field or adds,
  checks off, or moves back an entry, so it doesn't stay over the list.

An entry in the cart shows who checked it off and when, such as "Alex · Today,
5:48 PM", instead of who added it (owner, 2026-12-30), since that time shows
nowhere else until Clear cart records the purchase. Clear cart's own time is
neither recorded nor shown.

**Why:** Checked entries stay out of the way but are easy to uncheck after a
mistaken tap, and cleared items stay available to autocomplete and re-add.
Tapping an entry edits its details, so a separate circle moves it to the cart
(agent). Without Remove, an entry added by mistake or no longer wanted could
leave the list only with a false purchase or by forgetting its item, and
adding the name again brings a removed entry back (agent).

At first, a store's view showed and cleared only the checked entries whose items
it shows, so a cart left from one store could be out of sight in another's view,
with its purchases unrecorded. The owner chose headings from mockups over a store
line on each row, and over the store's name beside who checked the entry off.
[jubishop/groceries#209](https://github.com/jubishop/groceries/issues/209)
records the decisions.

**How a checked entry leaves the list, 2026-12-28:** its circle fills at once and
its row stays in place. One second after the last tap on a circle, every checked
row fades away together, quickly, and the rows below close the gap once. The
owner decided the second and that rows leave together. The rest is the agent's:

- **Only the row waits.** The check-off is saved and synced at the tap, with that
  tap's time and store, and In cart counts the entry at once.
- **The row keeps saying who added the entry** until it leaves, so its text
  doesn't change under a finger (2026-12-30).
- **Tapping the circle again** during the wait unchecks the entry in place.
- **Rows don't leave under a finger:** the wait lasts while someone touches the
  list or drags an entry. A tap or touch during the fade brings the rows back.
- **Clear cart** takes the waiting entries too.
- **Changing views, or coming back to the app,** ends the wait with no fade.
- **An entry the other phone checks off** fades with no wait, since nobody here
  tapped it.
- **Reduce Motion** keeps the wait and the fade, and closes the gap without
  sliding.

At first, the row left the moment its circle was tapped, so the check never
showed and a tap on the wrong entry was easy to miss. Rows leave together because
one leaving on its own would shift the others just as someone reaches for the
next, and they would check off the wrong one. The accepted cost is that checked
rows stay longer while someone keeps tapping.
[jubishop/groceries#177](https://github.com/jubishop/groceries/issues/177)
records the decisions, and the [app guide](ios-app.md#checking-entries-off) says
how the app does it.

### Offline-first sync — 2026-12-16

**Decision:** Each phone keeps a full local copy. Edits apply at once and sync
when connected, and concurrent edits merge field by field, with the latest
edit winning.

**Why:** Groceries must work with no signal, as in a store basement. This
differs deliberately from Screenr's iPhone app, which has no local database
and works only online.

### No push notifications in v1 — 2026-12-16

**Decision:** v1 sends no push notifications. While open, the app shows the
other phone's changes at once, since the server
[holds its request](sync-design.md#held-pulls--2026-12-22) until there is one
(owner, 2026-12-22), and it syncs on launch and on returning to the foreground.

**Why:** Without push there is no APNs key, notification code, or server
worker to maintain, and alerts can be added later on their own. The owner
confirmed on 2026-12-22 that the household doesn't need alerts.

### Adding by voice with Siri — 2026-12-23

**Decision:** Asking Siri to "Add milk, eggs and bread to Groceries" puts them
on the household's list without opening the app, even on a locked phone. Siri
only adds: it doesn't read the list, move items to the cart, remove them, or
clear the cart. Siri picks and fills the app's own action, through Apple's
Siri AI Developer Preview, which needs iOS 27.3 or later and Apple Intelligence
and works only in builds for internal testers. An Add Items shortcut on the same
action asks what to add, for Spotlight and the Action button. The rest is the
agent's:

- **Like typing on the Main List:** an item the household remembers comes back
  with its note, photo, and stores, and a new one belongs to no store and starts
  with a capital, as the keyboard would give it.
- **All or none:** a name given twice is added once, and if any name is empty
  or too long, nothing is added.
- **Names only:** Siri is told to leave amounts out, so "two gallons of milk"
  adds Milk. Groceries has no amounts, and one written in the note would replace
  the note the household keeps with the item.
- **The answer names what happened,** such as "Added Milk and Eggs. Bread was
  already on the list.", or says what to do, such as "Open Groceries and choose
  who you are first."
- **It works offline:** the answer never waits for the server.

**Why:** The owner wants to control Groceries from Siri, and chose adding alone
first as the most useful action, to see how well Siri handles the name
"Groceries" before building more. Both household iPhones qualify for the
preview, and an internal group is the app's only one. The agent passed over
Apple's Reminders actions, which are built around due dates and would compete
with Reminders for the same requests, and SiriKit's, which iOS 27 deprecates.
[jubishop/groceries#106](https://github.com/jubishop/groceries/issues/106)
records the decisions, and the
[app guide](ios-app.md#siri-and-shortcuts) says how it works.

### A record of use — 2026-12-24

**Decision:** Each phone records what people do in the app, where the phone was,
and why the app did what it did, and the household's server keeps it for
analysis. The owner decided two things:

- **Everything that might be useful,** as long as it is cheap and nobody using
  the app sees or feels it.
- **Locations with it,** for both members' phones, as long as that is cheap. This
  replaced the agent's rule that the location never syncs.

The rest is the agent's:

- **Locations come from the looks for a store** that the app
  [already takes](#the-store-the-phone-is-in--2026-12-22). Recording never asks
  the phone where it is, so there is none from the background.
- **Nothing waits for it:** no edit, sync, or screen is held up, made to fail, or
  started by what is recorded about it.
- **Only the household's server has it:** the other phone, Sentry, every log, and
  this public repository never do.
- **It ends:** the server drops what is older than 400 days, enough to compare a
  season with the year before, and a phone keeps at most the newest 20,000 events
  that wait to be sent.
- **No switch and no screen:** the question iOS asks for the location says that
  the household's server keeps it.
- **Left out:** the location in the background, looks that are more frequent or
  more precise, motion data, screen recordings, and every scroll and touch. Each
  would cost battery, another permission, or more than it could tell.

**Why:** The owner wants to tune Groceries from real use, first how it orders
items and decides on store visits. The synced records hold only how things ended
up: not how often an item was dragged, whether the phone was in the store a
check-off names, or that someone picked a view because the app showed the wrong
one. [jubishop/groceries#136](https://github.com/jubishop/groceries/issues/136)
records the decisions, and the
[sync design](sync-design.md#events--2026-12-24) lists what is recorded.

### Core list only in v1 — 2026-12-16

**Decision:** v1 has no extras, such as widgets, iPad, or extensions. Each
becomes its own issue later, as
[Siri](#adding-by-voice-with-siri--2026-12-23) did.

**Why:** The core offline-first list ships first, and extras follow once the
household has used it.

### Shown on the studio's site, with no download — 2026-12-28

**Decision:** Groceries has a page on the studio's site, at
`artisanalsoftware.com/groceries`, that shows and explains the whole app with
screenshots, and this repository's README shows it too. The owner decided:

- **Nobody can download it, and the page says so.** Groceries stays private to
  one household. Anyone else who wants it would have to install it themselves,
  with their own private server, from the source on GitHub, which the page's main
  button opens. It isn't a single-click install, but anyone with an agent could
  repurpose it to run for themselves.
- **The studio homepage gives it a small entry:** a card in a "Private apps" group
  that it shares with Honeydo, below the full entries of the public apps. The
  footer links its page, and the top menu doesn't.
- **The page looks like the rest of the site.**

The rest is the agent's:

- **One page,** with no feature pages or guides, since nobody can install the app
  to follow one.
- **The README says how to run a private copy,** since the page sends people there.
- **The screenshots show only made-up data,** from a
  [test that retakes them](ios-app.md#screenshots), since both repositories are
  public.

**Why:** The owner wants Groceries presented on the site as PodHaven and Screenr
are. [jubishop/groceries#180](https://github.com/jubishop/groceries/issues/180)
records the decisions, and
[jubishop/honeydo#101](https://github.com/jubishop/honeydo/issues/101) Honeydo's,
which were made together.

## Non-goals

An App Store release, accounts or sign-in, a web client, Android, push
notifications, and extensions.
