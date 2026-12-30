# Changelog

All notable changes to rsg-weaponcomp. Newest first.

## 3.5.3

### Fixed
- Bought parts such as stock tints and magazines showed on the bench but not on the held gun. Each part is now stored in its own slot on the carried weapon, including slots that belong to another part.
- A weapon saved with a part that is no longer offered for it (for example a cylinder material on a Volcanic pistol) can be customised again. The old part is dropped free of charge on the next purchase instead of the purchase being rejected and logged as a security alert.
- The factory part always stays first in its bench category, so a paid part can't be mistaken for the free one.

### Documentation
- `DOCS.md`: added the `/weaponparts` command.

## 3.5.2

### Fixed
- Weapon skins displayed wrongly when dual wielding two customised pistols. Components are now applied to and cleared from each hand's own weapon object with that hand's serial (previously the right hand only, looked up by weapon hash, so two guns of one model shared a serial and clearing one stripped both). Changing only the off-hand gun now also re-applies skins.

## 3.5.1

### Documentation
- `DOCS.md`: added a generated technical reference (dependencies, database, configuration, exports, callbacks, events, commands, items, locales) with code examples, read straight from the source.
