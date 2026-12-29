# Forest Cycle

Forest Cycle brings a 24-minute Dawn, Day, Twilight and Night cycle to offline forest exploration in Warrior Cats: Clans of the Forest. The sun and moon move across the sky. In Detail mode, forest shadows follow them.

## Install

With the game closed and UE4SS already working, extract the ForestCycle folder into Wrc/Binaries/Win64/ue4ss/Mods. Check that ForestCycle/Scripts/main.lua and ForestCycle/enabled.txt sit directly inside the mod folder at their respective paths. Back up any earlier ForestCycle folder before replacing it.

Open Settings → Gameplay → Night and day cycle. Basic runs the cycle with the original shadow direction. Detail also moves the directional light. Off releases the lighting override and restores modified sunning spots.

## Sunning spots

During Night the mod hides the sunlight effect on loaded sunning spots and suppresses their pawn-overlap triggers. Dawn restores the components changed for Night. This applies to newly approached spots. An interaction already underway can finish.

For a quick check, approach a known working sunning spot in Night and try to rest. At Dawn or after switching to Off, step away and approach the same spot again. UE4SS.log records how many effects and overlaps changed. Behavior at each spot still requires in-game verification in this release candidate.

## Uninstall

Select Off, close the game and remove the ForestCycle folder from Mods. Restore your previous folder if you are reverting an update.
