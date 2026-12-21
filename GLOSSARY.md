# Santa's Workshop Factory

An isometric papercraft factory game: raw materials flow along belts through workshop buildings and become presents for Santa's Sleigh.

## Language

### Buildings

**Building**:
Anything placed on the grid: a Belt, Splitter, Merger, Supply, Workstation or Santa's Sleigh.
_Avoid_: Object, machine, structure

**Supply**:
A building that produces a chosen raw material and pushes it onto belts leading away from it.
_Avoid_: Store, source, spawner

**Belt**:
A one-cell conveyor that carries items one cell at a time in the direction it faces.
_Avoid_: Conveyor, belt segment

**Splitter**:
A one-cell building that takes items from one input and hands them out to its other sides in turn.

**Merger**:
A one-cell building that takes items from several inputs in turn and sends them out of one output.

**Workstation**:
A building, 1×1, 2×1 or 2×2, that turns ingredients into a product by following its chosen Recipe, as long as Elves are working at it.
_Avoid_: Machine, elf (for the building), worker

**Santa's Sleigh**:
The building finished items are delivered into, earning Christmas Cheer and filling Orders.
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
The currency spent on hiring Elves and placing Supplies.
_Avoid_: Money, gold, points

**Order**:
A request for a number of a specific item to be delivered to Santa's Sleigh.
