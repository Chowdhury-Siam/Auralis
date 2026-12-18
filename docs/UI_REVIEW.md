# Auralis UI review

## Findings and changes

| Area | Finding | Change |
| --- | --- | --- |
| Music Home | Shelf actions could squeeze headings on narrow layouts with large text. | Keep headings and actions on separate lines when space is tight. |
| Browse and collections | Empty and disconnected screens used oversized icons, plain messages, or different card shapes. The Video results heading could repeat an empty state. | Use compact, themed status cards across Browse, Library, Playlists, and Video History. Show the Video matching heading when there are results. |
| Song and video actions | The Options and Info tabs lived below the content. The information view used ungrouped label and value pairs. | Put the tabs above the content. Group each metadata field in its own card and keep values selectable. |
| Lyrics and visualizer | The panel selector used default chip styling. The Synced and Static labels competed with transport buttons at large text sizes. Inactive lines stayed blurred during manual reading. | Use shared selection styling, give mode controls their own row when needed, and keep manually scrolled lyrics sharp. Automatic follow retains the focus and movement effects. |
| Video Browse and playback | Folder and queue controls used different chip treatments. The minimized player had a generic icon, and playback errors used a bare text layout. | Use the shared selector style, show episode artwork in the mini-player, and give playback errors a compact recovery card. |
| AniList and cache reports | Title search and cache report states used different loading, empty, and detail layouts. | Use the shared status and option card styles. |
| Transient feedback | Desktop notices could span the window, and notices from the lyrics actions could cover transport. | Limit notice width and leave space above the immersive lyrics controls when the window allows it. |
| Settings and setup | The Lyrics & artwork name no longer matched the category. | Call it Lyrics management in the app, setup, and guides. |

## Review scope

The interface review covered Music and Video Home, Browse, Library, collections, playlists, artists, history, playback, lyrics, visualizers, account setup, Settings, sync, backups, stats, updates, metadata search, and shared menus and dialogs. Native file pickers, permission prompts, and installer interfaces use their platform presentation. Layout validation included Flutter widget tests for Android and Windows target variants, narrow windows, and enlarged text.
