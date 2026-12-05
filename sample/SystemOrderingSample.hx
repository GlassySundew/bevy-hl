import bevy.System;
import bevy.SystemList;
import bevy.World;

class SystemOrderingSample {
    public static function run() {
        final world = new World(Relative);
        final systems = world.activeSystems;
        final log = [];
        final render = new OrderRender(world, log, "render");
        final input = new OrderInput(world, log, "input");
        final relationA = new OrderRelation(world, log, "relation A");
        final relationB = new OrderRelation(world, log, "relation B");
        systems.add(new OrderTail(world, log, "tail")).add(render)
            .add(new OrderMovement(world, log, "movement"))
            .add(relationA.updateBefore(OrderMovement))
            .add(relationB);
        render.priority = 500;
        step(world, log, "relation A,movement,tail,render,relation B");

        systems.add(input).add(new OrderInput(world, log, "input 2"));
        relationA.updateAfter(OrderInput);
        relationB.updateAfter(OrderRender);
        step(world, log, "input,input 2,relation A,movement,tail,render,relation B");
        step(world, log, "input,input 2,relation A,movement,tail,render,relation B");

        final nested = new OrderNestedList(world, "Nested");
        nested.add(render);
        step(world, log, "relation B,input,input 2,relation A,movement,tail");
        systems.add(nested);
        step(world, log, "relation B,input,input 2,relation A,movement,render,tail");
        world.close();

        final legacy = new World();
        legacy.activeSystems.add(new OrderRender(legacy, log, "render").updateAfter(OrderInput))
            .add(new OrderMovement(legacy, log, "movement"))
            .add(new OrderInput(legacy, log, "input"));
        step(legacy, log, "movement,render,input");
        legacy.close();

        final cycleWorld = new World(Relative);
        final cycleA = new OrderCycleA(cycleWorld, log, "cycle A");
        final cycleB = new OrderCycleB(cycleWorld, log, "cycle B");
        cycleWorld.activeSystems.add(new OrderInput(cycleWorld, log, "input"))
            .add(cycleA)
            .add(cycleB);
        var cycle = "";
        try cycleWorld.update(1) catch (error:haxe.Exception) cycle = error.message;
        if (cycle.indexOf("ActiveSystems") < 0 || cycle.indexOf("OrderCycleA") < 0
            || cycle.indexOf("OrderCycleB") < 0 || log.length != 0)
            throw "Relative ordering failed to diagnose a cycle before running children";
        cycleB.deactivate();
        step(cycleWorld, log, "input,cycle A");

        final nestedCycle = new SystemList(cycleWorld, "NestedCycle");
        nestedCycle.add(cycleA).add(cycleB);
        cycleWorld.activeSystems.add(nestedCycle);
        cycleWorld.update(1);
        if (cycleWorld.updateErrors.length != 1
            || cycleWorld.updateErrors[0].error.message.indexOf("NestedCycle") < 0 || log.join(",") != "input")
            throw "Nested ordering cycle should be isolated from the surrounding list";
        cycleWorld.close();
    }

    static function step(world:World, log:Array<String>, expected:String) {
        world.update(1);
        final actual = log.join(",");
        if (world.hasUpdateErrors || actual != expected)
            throw 'Expected update order "$expected", got "$actual"';
        log.resize(0);
    }
}

private class OrderInput extends System {
    final log:Array<String>;
    final label:String;

    public function new(world:World, log:Array<String>, label:String) {
        super(world);
        this.log = log;
        this.label = label;
    }

    @:update function record() {
        log.push(label);
    }
}

private class OrderRender extends OrderInput {}
private class OrderTail extends OrderInput {}
private class OrderRelation extends OrderInput {}

@:updateBefore(OrderTail)
private class OrderNestedList extends SystemList {}

@:priority(10)
@:updateAfter(OrderInput)
@:updateBefore(OrderRender)
@:updateBefore(OrderTail)
private class OrderMovement extends OrderInput {}

@:updateAfter(OrderCycleB)
private class OrderCycleA extends OrderInput {}

@:updateAfter(OrderCycleA)
private class OrderCycleB extends OrderInput {}
