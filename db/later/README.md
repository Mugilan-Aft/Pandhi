# Migrations that must wait

Files here are finished but **must not be applied yet**. Each one says what has to happen first. When it has happened, move the file to `db/migrations`, ask the owner, and apply it like any other.

| File                                         | Wait until                              |
| -------------------------------------------- | --------------------------------------- |
| `20261220100000_take_away_pin_functions.sql` | Every till runs version 0.5.0 or later. |
