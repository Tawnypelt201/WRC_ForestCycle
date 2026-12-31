# Forest Cycle v0.1.0

Forest Cycle brings a Day/Night cycle to Warrior Cats: Clans of the Forest. The sun and moon gradually move across the sky in a 24-minute day that moves from day, twilight, night and dawn. In an optional Detail mode, the shadows of the forest follow the path of the light from sun or moon.

<img width="1200" height="666" alt="image" src="https://github.com/user-attachments/assets/726b0db0-5b37-48e5-8c61-d12fe8a40bdb" />

## Install

With the game closed and UE4SS already working, extract the ForestCycle folder into Wrc/Binaries/Win64/ue4ss/Mods. Check that ForestCycle/Scripts/main.lua and ForestCycle/enabled.txt sit directly inside the mod folder at their respective paths. Back up any earlier ForestCycle folder before replacing it.

Open Settings → Gameplay → Night and day cycle. Detail mode is reccomended and adds directional light that affects shadows. Basic mode runs the cycle with less light effects and the original shadow direction. Off releases the lighting override and restores permanent daytime.

## Known issues (upd 31.12.26)

- I'm still finessing the colours – the mod was tested in ThunderClan territory and the different light overrides might look a little odd. Feedback more than welcome. 
- One tester reported it didn't work for them, looking into it.
- Want to add a perma-night mode.

## Improvements

During Night the mod hides the sunlight effect on loaded sunning spots. Dawn restores the components changed for Night. This applies to newly approached spots. An interaction already underway can finish.

## Uninstall

Select Off, close the game and remove the ForestCycle folder from Mods. Restore your previous folder if you are reverting an update.

## Credit
AI disclosure: Codex was used to help with the Lua for this mod. I'm just a Warriors fan with limited technical knowledge trying to make the game more enjoyable. Thank you to Clan Mod Studio/HexOffender for the mod inspiration and sharing details from the game.
