# Animation Speed

Add a 1×–8× slider for dice rolls, Skip rerolls, passive item effects after rolls, and scoring in Dice Have No Eyes. Compatible with build `2026.11.27-76d72f4`.

## Install

Close the game. Download `Animation-Speed-v*.zip` from **Releases** and extract it into your game save folder. You can also download [game_state.lua](src/game_state.lua) and place it at `src/game_state.lua` inside that folder.

- **Windows** `%APPDATA%\dice_have_no_eyes\`
- **Steam Deck / Proton** `steamapps/compatdata/4535880/pfx/drive_c/users/steamuser/AppData/Roaming/dice_have_no_eyes/` in your Steam library

Start the game and open **Options → Accessibility → Animation Speed**. The slider applies an extra multiplier to the current speed, with **1×** as the default.

To uninstall, close the game and delete `src/game_state.lua` from your save folder.
