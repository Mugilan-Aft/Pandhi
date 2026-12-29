# Prices by room

Every dish is sold in every room, at the price of that room.

| Where the guest is                | Price used                                    |
| --------------------------------- | --------------------------------------------- |
| AC or Non-AC room, with its price | The price typed for that room                 |
| A room without its own price      | The dish's **Price**                          |
| Takeaway                          | The dish's **Price**                          |
| Delivery                          | The delivery price, else the dish's **Price** |

**Entering them.** Menu > Add item: type **Price**, then a price for each room. An empty room uses Price. The dish and its room prices are saved together (`app.save_dish`), or not at all. "Set prices for a room" fills one room with Price + a percentage for every dish, and asks before it replaces prices that were typed.

**How a bill finds the price.** `app.menu_price_paise` is the only place that decides. A bill takes its room from its table, or from the Non-AC room when there is no table. Items added later pay the price of the room the bill is in. If a bill moves to another room, what was ordered keeps its price and new items pay the new room's price.

**The QR menu.** The table's code decides the room, on the server. The phone sends the price it showed for each dish. If the menu changed meanwhile, nothing is ordered: the phone shows the new prices and asks again. The total in the cart is an estimate; the bill is always calculated by Postgres.

**Add-ons have one price** for all rooms. The database could hold a price for each room, but there is no screen for it.

**The old dine-in price.** Earlier versions had one dine-in price for all rooms, and no screen to change it. A dish that still has one shows it in the room fields. Saving the dish turns it into room prices, so what guests pay does not change.
