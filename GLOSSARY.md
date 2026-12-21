# Santa's Workshop Factory

An isometric papercraft factory game: raw materials flow along belts through workshop buildings and become presents for Santa's Sleigh.

## Language

### Buildings

**Building**:
Anything placed on the grid: a Belt, Junction, Supply, Workstation or Santa's Sleigh.
_Avoid_: Object, machine, structure

**Supply**:
A building that produces a chosen raw material and pushes it onto belts leading away from it.
_Avoid_: Store, source, spawner

**Belt**:
A one-cell conveyor that carries items one cell at a time in the direction it faces, taking them in from its back or sides.
_Avoid_: Conveyor, belt segment

**Junction**:
A one-cell building that takes items from all its inputs in turn and hands them to all its outputs in turn; the belts laid around it make it split or merge a line.
_Avoid_: Splitter, merger

**Workstation**:
A building, 1×1, 2×1 or 2×2, that turns ingredients into a product by following its chosen Recipe, as long as Elves are working at it.
_Avoid_: Machine, elf (for the building), worker

**Workstation kind**:
What sort of Workstation it is, such as a Carving Bench, which fixes its size and the Recipes it can follow.
_Avoid_: Worker, workstation type

**Santa's Sleigh**:
The building finished items are delivered into to fill Orders.
_Avoid_: Sink, delivery point, store

### Production

**Item**:
A single unit of material or product travelling through the factory.
_Avoid_: Resource, product (as a general term)

**Recipe**:
The ingredients a Workstation consumes and the product it makes from them.

**Elf**:
A worker you hire and place on a free cell beside one side of a Workstation; more Elves at one Workstation make it produce faster.
_Avoid_: Worker

### Progress

**Christmas Cheer**:
The currency earned by filling Orders and spent on hiring Elves and placing Supplies.
_Avoid_: Money, gold, points

**Order**:
A request, part of a Round, for a number of a specific item to be delivered to Santa's Sleigh; it pays less Christmas Cheer the longer it takes.

**Round**:
A stretch of play in which the factory runs until all of that Round's Orders are filled; building happens between Rounds or while paused.
_Avoid_: Wave, level
