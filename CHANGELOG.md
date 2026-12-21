# Changelog

All notable changes to rsg-weaponcomp. Newest first.

## 3.5.2

### Fixed
- Weapon skins displayed wrongly when dual wielding two customised pistols. Components are now applied to and cleared from each hand's own weapon object with that hand's serial (previously the right hand only, looked up by weapon hash, so two guns of one model shared a serial and clearing one stripped both). Changing only the off-hand gun now also re-applies skins.

## 3.5.1

### Documentation
- `DOCS.md`: added a generated technical reference (dependencies, database, configuration, exports, callbacks, events, commands, items, locales) with code examples, read straight from the source.
