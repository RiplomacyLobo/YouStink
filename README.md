# You Stink!

An ArcheAge Classic addon that tells you when your outfit needs a wash.

- **Costume and underwear:** synthesis costumes and undergarments have bonus stats on a charge that runs out. When the charge on your equipped costume, undershirt or underpants is gone, You Stink! pops up with the item's icon and "bonus stats off. Wash it!".
- **Powerstone pets:** when the powerstone gear on your summoned pet (Pirate Parrot, Bloomfang, Kindled Spirit, Molangs, Conker's Cube and others) has expired, it shows up in the same pop-up.

## What you'll see

- **On login:** a chat line for each charged costume or underwear piece with its time left, e.g. `Costume (Melee Basic Costume): 26d 3h left.`
- **An hour before a charge runs out:** one chat line as a heads-up.
- **When something has run out:** the pop-up, plus a chat line. Click **Got it** to close it. It comes back every login until the item is washed, replaced or taken off.

Shift + drag the "YOU STINK!" title to move the pop-up. The spot is remembered.

## Preview

Want to see it without waiting a month? Click the **gear icon next to You Stink! in the game's addon list**. The addon pretends your current costume, underwear and pet gear have run out and shows the pop-up. Click the gear again to stop. Preview is always off after a reload.

## Good to know

- Powerstone pet gear has no countdown that addons can read. You Stink! notices the gear has expired because the gear's buff (e.g. "Bloomfang Powerstone") disappears while the pet is summoned. So it only checks pets that are out.
- Click the big /stinks icon on the pop-up to pick a different icon if you like.

## Install

1. Copy the `you_stink` folder into your ArcheAge Classic `Addon` folder (usually `Documents\AAClassic\Addon`). The file must end up at `Addon\you_stink\main.lua`.
2. Enable **You Stink!** in the in-game addon list.
3. Log in. Chat shows `[You Stink!] Loaded.`

Made by Leviathan.
