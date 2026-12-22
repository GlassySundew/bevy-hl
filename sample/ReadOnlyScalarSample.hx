import bevy.System;
import bevy.World;

private enum abstract ReadOnlyScalarCommand(Int) {
    var Ally;
    var Unally;
}

private typedef ReadOnlyScalarTag = ReadOnlyScalarCommand;

class ReadOnlyScalarSample extends System {
    var observed:Null<ReadOnlyScalarTag>;

    static function main() {
        final world = new World();
        final system = new ReadOnlyScalarSample(world);
        system.attachTo(world.activeSystems);
        final command:ReadOnlyScalarTag = Unally;
        world.add(world.spawn(), command);
        world.update(1);
        if (system.observed != command)
            throw "Read-only listener lost the command value";

        #if bevy_inline_components
        final query = world.getQuery([ReadOnlyScalarTag]);
        final borrowed = query.withReadOnly(rows -> {
            final commandAt = rows.read(ReadOnlyScalarTag);
            final value:ReadOnlyScalarTag = commandAt(0).value;
            return value;
        });
        if (borrowed != command)
            throw "Read-only query lost the command value";
        #end

        world.close();
    }

    @:upd
    function readCommand(@:read_only command:ReadOnlyScalarTag) {
        observed = command.value;
    }
}
