import bevy.Entity;
import bevy.Native;
import bevy.SystemList;
import bevy.World;

class Main {
    static function main() {
        trace('Bevy HashLink bridge ABI ${Native.bridge_version()}');
        SystemOrderingSample.run();
        checkSystemPausing();

		final relationWorld = new World();
		final inventory = relationWorld.spawn();
		final otherInventory = relationWorld.spawn();
		final slot = relationWorld.spawn();
		final secondSlot = relationWorld.spawn();
		if (relationWorld.related(inventory, ItemSlotParent).length != 0
			|| relationWorld.relatedCount(inventory, ItemSlotParent) != 0
			|| relationWorld.parentOf(slot, ItemSlotParent) != null)
			throw "Empty relationship was not empty";
		relationWorld.add(slot, new ItemSlotParent(inventory));
		relationWorld.add(secondSlot, new ItemSlotParent(inventory));
		relationWorld.add(slot, new BelongingParent(inventory));
		final slotQuery = relationWorld.getQuery([ItemSlotParent]);
		if (relationWorld.parentOf(slot, ItemSlotParent) != inventory
			|| relationWorld.get(slot, ItemSlotParent).target != inventory
			|| slotQuery.length != 2
			|| relationWorld.relatedCount(inventory, ItemSlotParent) != 2
			|| relationWorld.relatedCount(inventory, BelongingParent) != 1
			|| relationWorld.related(inventory, ItemSlotParent).join(",") != [slot, secondSlot].join(",")
			|| relationWorld.related(inventory, BelongingParent).join(",") != [slot].join(","))
			throw "Relationship link or independent kind failed";
		final detachedSnapshot = relationWorld.related(inventory, ItemSlotParent);
		detachedSnapshot.resize(0);
		if (relationWorld.related(inventory, ItemSlotParent).length != 2)
			throw "Relationship snapshot changed native target";
		#if (debug || ecs_duplicate_add_check)
		var duplicateRelationRejected = false;
		try relationWorld.add(slot, new ItemSlotParent(otherInventory))
		catch (_:haxe.Exception) duplicateRelationRejected = true;
		if (!duplicateRelationRejected || relationWorld.parentOf(slot, ItemSlotParent) != inventory)
			throw "Duplicate relationship add changed parent";
		#end
		relationWorld.replace(slot, new ItemSlotParent(otherInventory));
		if (relationWorld.relatedCount(inventory, ItemSlotParent) != 1
			|| relationWorld.relatedCount(otherInventory, ItemSlotParent) != 1
			|| relationWorld.related(inventory, ItemSlotParent).join(",") != [secondSlot].join(",")
			|| relationWorld.related(otherInventory, ItemSlotParent).join(",") != [slot].join(","))
			throw "Immediate reparent failed";
		slotQuery.componentStorages[0].replace(slot, new ItemSlotParent(inventory));
		if (relationWorld.parentOf(slot, ItemSlotParent) != inventory
			|| relationWorld.related(otherInventory, ItemSlotParent).length != 0)
			throw "Dynamic relationship storage replacement failed";
		final goneParent = relationWorld.spawn();
		relationWorld.despawn(goneParent);
		var invalidReparentRejected = false;
		try relationWorld.replace(slot, new ItemSlotParent(goneParent))
		catch (_:haxe.Exception) invalidReparentRejected = true;
		if (!invalidReparentRejected || relationWorld.parentOf(slot, ItemSlotParent) != inventory
			|| relationWorld.get(slot, ItemSlotParent).target != inventory)
			throw "Invalid reparent changed existing relationship";
		relationWorld.replace(slot, new ItemSlotParent(otherInventory));
		if (!relationWorld.remove(slot, ItemSlotParent)
			|| relationWorld.remove(slot, ItemSlotParent)
			|| relationWorld.parentOf(slot, ItemSlotParent) != null
			|| relationWorld.relatedCount(otherInventory, ItemSlotParent) != 0
			|| relationWorld.related(otherInventory, ItemSlotParent).length != 0)
			throw "Relationship unlink failed";
		relationWorld.add(slot, new ItemSlotParent(inventory));
		relationWorld.despawn(inventory);
		if (relationWorld.parentOf(slot, ItemSlotParent) != null
			|| relationWorld.parentOf(secondSlot, ItemSlotParent) != null
			|| relationWorld.has(slot, ItemSlotParent)
			|| slotQuery.length != 0
			|| !relationWorld.entityExists(slot)
			|| !relationWorld.entityExists(secondSlot)
			|| relationWorld.parentOf(slot, BelongingParent) != null)
			throw "Parent despawn did not detach live children";
		relationWorld.add(slot, new ItemSlotParent(otherInventory));
		relationWorld.despawn(slot);
		if (relationWorld.relatedCount(otherInventory, ItemSlotParent) != 0
			|| relationWorld.related(otherInventory, ItemSlotParent).length != 0)
			throw "Child despawn left stale target entry";
		var invalidLinkRejected = false;
		try relationWorld.add(secondSlot, new ItemSlotParent(inventory))
		catch (_:haxe.Exception) invalidLinkRejected = true;
		if (!invalidLinkRejected || relationWorld.parentOf(secondSlot, ItemSlotParent) != null)
			throw "Invalid parent was accepted";

		final destroyQuery = relationWorld.getQuery([ItemSlotParent], [Sleeping]);
		final extraSlot = relationWorld.spawn();
		final sleepingSlot = relationWorld.spawn();
		relationWorld.add(secondSlot, new ItemSlotParent(otherInventory));
		relationWorld.add(extraSlot, new ItemSlotParent(otherInventory));
		relationWorld.add(sleepingSlot, new ItemSlotParent(otherInventory));
		relationWorld.add(sleepingSlot, new Sleeping());
		destroyQuery.deactivate();
		if (relationWorld.despawnQuery(destroyQuery) != 0)
			throw "Inactive query despawned entities";
		destroyQuery.activate();
		if (relationWorld.despawnQuery(destroyQuery) != 2
			|| relationWorld.entityExists(secondSlot) || relationWorld.entityExists(extraSlot)
			|| relationWorld.related(otherInventory, ItemSlotParent).join(",") != [sleepingSlot].join(",")
			|| relationWorld.despawnQuery(destroyQuery) != 0)
			throw "Query despawn did not remove exactly the current matches";
		relationWorld.close();

        final chainWorld = new World();
		final sameFrameSystems = new SystemList(chainWorld, "SameFrameChain");
		chainWorld.activeSystems.add(sameFrameSystems);
		final sameFrameSpawn = new SameFrameSpawnSystem(chainWorld);
		final sameFrameRepl = new SameFrameReplSystem(chainWorld);
		final sameFrameObserve = new SameFrameObserveSystem(chainWorld);
		sameFrameSystems
			.add(sameFrameSpawn)
			.add(sameFrameRepl)
			.add(sameFrameObserve);
		chainWorld.update(0.01);
		if (sameFrameObserve.matches != 1 || chainWorld.getQuery([ChainReady]).length != 1)
			throw "Same-frame structural query chain failed";
		chainWorld.close();

		final world = new World();
		final lifecycle = new LifecycleSystem( world );
		final lifecycleEvents : Array<String> = [];
		final lifecycleSubscription = lifecycle.observeLifecycle( event -> lifecycleEvents.push( Std.string( event ) ) );
		lifecycle.attachTo( world.activeSystems );
		lifecycle.detach();
		if ( lifecycle.log.join( "," ) != "activate,stop:Removed,cleanup-second,cleanup-first"
			|| lifecycleEvents.join( "," ) != "Started,Stopped(Removed)" )
			throw 'System activation lifetime failed: ${lifecycle.log} / $lifecycleEvents';
		lifecycleSubscription.unsubscribe();
		lifecycle.attachTo( world.activeSystems );
		lifecycle.detach();
		if ( lifecycleEvents.length != 2 || lifecycle.log.length != 8 )
			throw "Lifecycle scope or subscription persisted incorrectly";

		final firstLifecycleList = new SystemList( world, "FirstLifecycleList" );
		final secondLifecycleList = new SystemList( world, "SecondLifecycleList" );
		world.activeSystems.add( firstLifecycleList ).add( secondLifecycleList );
		final nestedLifecycle = new LifecycleSystem( world );
		firstLifecycleList.add( nestedLifecycle );
		secondLifecycleList.add( nestedLifecycle );
		secondLifecycleList.detach();
		firstLifecycleList.detach();
		if ( nestedLifecycle.log.join( "," ) != "activate,stop:Reparented,cleanup-second,cleanup-first,activate,stop:ParentStopped,cleanup-second,cleanup-first"
			|| nestedLifecycle.lifecycleState != Inactive )
			throw 'Nested or reparented lifecycle failed: ${nestedLifecycle.log}';

		final failingActivation = new FailingActivationSystem( world );
		var activationRejected = false;
		try failingActivation.attachTo( world.activeSystems ) catch ( _ : haxe.Exception ) activationRejected = true;
		if ( !activationRejected || failingActivation.lifecycleState != Inactive || failingActivation.parent != null
			|| failingActivation.log.join( "," ) != "activation-failed,cleanup" )
			throw 'Failed activation was not rolled back: ${failingActivation.log}';

		final failingList = new SystemList( world, "FailingList" );
		final startedChild = new LifecycleSystem( world );
		failingList.add( startedChild ).add( new FailingActivationSystem( world ) );
		var listRejected = false;
		try failingList.attachTo( world.activeSystems ) catch( _ : haxe.Exception ) listRejected = true;
		if ( !listRejected || failingList.parent != null || failingList.lifecycleState != Inactive
			|| startedChild.parent != failingList || startedChild.lifecycleState != Inactive
			|| startedChild.log.join( "," ) != "activate,stop:ParentStopped,cleanup-second,cleanup-first" )
			throw "Failed list activation did not roll back its started children";
		final config = new GameConfig( 2.5 );
		world.insertResource( IGameConfig, config );
        if ( world.resource( IGameConfig ) != config || world.tryResource( IGameConfig ) != config
            || world.getService( IGameConfig ) != config || !world.hasResource( IGameConfig ) )
			throw "Typed resource storage failed";
		final resourceSystem = new ResourceSystem( world );
		if ( resourceSystem.resourceTypes.length != 1
			|| resourceSystem.resourceTypes[0] != "IGameConfig" )
			throw "System resource metadata was not collected";
		resourceSystem.attachTo( world.activeSystems );
		final beforeChainedSpawn = world.activeEntities.length;
		final chainedSpawn = world.spawn().add(
			world,
			new Position( 4, 5 ),
			new Velocity( 6, 7 )
		);
		if ( world.activeEntities.length != beforeChainedSpawn + 1
			|| !world.has( chainedSpawn, Position ) || !world.has( chainedSpawn, Velocity ) )
			throw "Fluent Entity.add evaluated its receiver more than once";
		world.despawn( chainedSpawn );
        final moving = world.spawn();
        final sleeping = world.spawn();
		final movingHandle = world.makeHandle( moving );
		final wrongGeneration : bevy.EntityHandle = { ent : cast moving, gen : movingHandle.gen + 1 };
		if ( !world.isHandleValid( movingHandle ) || world.isHandleValid( wrongGeneration )
			|| world.isHandleValid( null ) )
			throw "World handle validation failed";

        world.add(moving, new Position(1, 2));
        world.add(moving, new Velocity(0.5, -1));
		world.add( moving, ( 3 : PrimitiveFlag ) );
		#if (debug || ecs_duplicate_add_check)
		var duplicateAddRejected = false;
		try world.add( moving, new Position( 99, 99 ) )
		catch ( error : haxe.Exception )
			duplicateAddRejected = error.message.indexOf( "duplicate component Position" ) >= 0;
		if ( !duplicateAddRejected || world.get( moving, Position ).x != 1 )
			throw "Duplicate component add check failed";
		#end
		final worldReplacement = new Position( 1, 2 );
		if ( world.replace( moving, worldReplacement ) != worldReplacement
			|| world.get( moving, Position ) != worldReplacement )
			throw "World component replacement failed";
		final entityReplacement = new Position( 1, 2 );
		if ( moving.replace( world, entityReplacement ) != moving
			|| world.get( moving, Position ) != entityReplacement )
			throw "Fluent entity component replacement failed";
		final primitiveQuery = world.getQuery( [PrimitiveFlag] );
		if ( primitiveQuery.length != 1
			|| ( cast primitiveQuery.componentStorages[0].get( moving ) : PrimitiveFlag ) != 3 )
			throw "Primitive component query failed";

        world.add(sleeping, new Position(10, 20));
        world.add(sleeping, new Velocity(99, 99));
        world.add(sleeping, new Sleeping());

		final inspectedEntities = world.entities();
		final inspectedComponents = world.componentsOf( moving );
		if ( inspectedEntities.length != 2
			|| inspectedComponents.length != 3
			|| !Lambda.exists( inspectedComponents, storage -> storage.componentType == "PrimitiveFlag" )
			|| !Lambda.exists( inspectedComponents, storage -> storage.shortComponentType == "Position" ) )
			throw "World introspection failed";

        // Component objects are owned through native Bevy storage at this point.
        hl.Gc.major();

        final movingQuery = world.getQuery([Position, Velocity], [Sleeping]);
        if (movingQuery.entities.length != 1 || movingQuery.entities[0] != moving)
            throw "Persistent query entity snapshot failed";
		final storageReplacement = new Velocity( 0.5, -1 );
		if ( movingQuery.componentStorages[1].replace( moving, storageReplacement ) != storageReplacement
			|| movingQuery.componentStorages[1].get( moving ) != storageReplacement )
			throw "Dynamic component storage replacement failed";
        final queriedPosition:Position = movingQuery.componentStorages[0].get(moving);
        if (queriedPosition.x != 1 || moving.id != moving.handle)
            throw "Runtime query component view failed";
        var iterated = 0;
        movingQuery.iterUntyped((entity, components) -> {
            final values:Array<Dynamic> = cast components;
            if (entity != moving || (cast values[1]:Velocity).x != 0.5)
                throw "Untyped query iteration returned incorrect values";
            iterated++;
        });
        if (iterated != 1 || movingQuery.excludeComponentStorage.length != 1)
            throw "Untyped query iteration failed";

        final movement = new MovementSystem(world);
		final conditionallyAddedEntity = world.spawn();
		final conditionallyAddedPosition = new Position( 8, 9 );
		if ( movement.addPositionIfMissing( conditionallyAddedEntity, conditionallyAddedPosition ) != conditionallyAddedEntity
			|| world.get( conditionallyAddedEntity, Position ) != conditionallyAddedPosition )
			throw "System addComponentIfMissing did not add a missing component";
		final ignoredPosition = new Position( 80, 90 );
		if ( movement.addPositionIfMissing( conditionallyAddedEntity, ignoredPosition ) != conditionallyAddedEntity
			|| world.get( conditionallyAddedEntity, Position ) != conditionallyAddedPosition )
			throw "System addComponentIfMissing replaced an existing component";
		world.despawn( conditionallyAddedEntity );
		final replacementPosition = new Position( 1, 2 );
		if ( movement.replacePosition( moving, replacementPosition ) != moving
			|| world.get( moving, Position ) != replacementPosition )
			throw "Explicit component replacement failed";
        if (movement.priority != 10)
            throw "System macro did not collect class priority metadata";
        movement.attachTo( world.activeSystems );
        if (movement.lifecycleState != Active || movement.parent != world.activeSystems)
            throw "System did not attach to the world";
        world.update(1);
		if ( resourceSystem.observedSpeed != 2.5 )
			throw "Automatic system resource injection failed";
		resourceSystem.detach();
        movement.detach();
        if (movement.updates != 1 || movement.lifecycleState != Inactive)
            throw "System activation lifecycle failed";

        final position = world.get(moving, Position);
        if (position == null || position.x != 1.5 || position.y != 1)
            throw 'Unexpected position: $position';
        final sleepingPosition = world.get(sleeping, Position);
        if (sleepingPosition == null || sleepingPosition.x != 10 || sleepingPosition.y != 20)
            throw "System exclusion filter failed";

        if (!world.has(moving, Velocity))
            throw "Velocity should exist";
        if (!world.remove(moving, Velocity) || world.has(moving, Velocity))
            throw "Velocity removal failed";
        if (movingQuery.length != 0)
            throw "Persistent query did not observe a structural change";
        movingQuery.componentStorages[1].add(moving, new Velocity(2, 3), world);
        if (movingQuery.length != 1)
            throw "Runtime component storage add failed";
        movingQuery.componentStorages[1].remove(moving, world);

        final pulses = SystemList.atRate(world, 4, "QuarterSecondPulses");
        final pulse = new PulseSystem(world);
        pulses.add(pulse);
        world.activeSystems.add(pulses);
        world.update(0.6);
        world.update(0.15);
        if (pulse.ticks != 3 || pulse.elapsed != 0.75)
            throw 'Fixed-rate SystemList failed: ${pulse.ticks} ticks, ${pulse.elapsed}s';
        if (world.activeSystems.find(PulseSystem) != pulse)
            throw "Nested system lookup failed";

        final damageEvents = new DamageEventSystem(world);
        pulses.add(damageEvents);
        final immediateDamageEvents = new DamageEventSystem(world);
        immediateDamageEvents.attachTo( world.activeSystems );
        final secondDamageEvents = new DamageEventSystem(world);
        secondDamageEvents.attachTo( world.activeSystems );
        final damageEmitter = new DamageEventEmitterSystem(world);
        damageEmitter.attachTo( world.activeSystems );
        world.send(new DamageEvent(7));
        world.update(0.1);
        if (damageEvents.received != 0)
            throw "A rate-limited event system ran before its clock tick";
        if (immediateDamageEvents.received != 2 || immediateDamageEvents.totalDamage != 10)
            throw "Offset-zero events were not delivered in their emitting tick";
        if (secondDamageEvents.received != 2 || secondDamageEvents.totalDamage != 10)
            throw "A shared typed event channel did not deliver to every reader";
        world.update(0.15);
        if (damageEvents.received != 0)
            throw "An event survived beyond its delivery tick";
        if (immediateDamageEvents.received != 2 || immediateDamageEvents.totalDamage != 10)
            throw "An offset-zero event was delivered more than once";

        world.send(new DamageEvent(11), 1);
        world.update(0.05);
        if (immediateDamageEvents.received != 2)
            throw "An offset-one event was delivered too early";
        world.update(0.05);
        if (immediateDamageEvents.received != 3 || immediateDamageEvents.totalDamage != 21)
            throw "An offset-one event was not delivered on the next tick";

        world.send(new DamageEvent(13), 2);
        world.update(0.05);
        world.update(0.05);
        if (immediateDamageEvents.received != 3)
            throw "An offset-two event was delivered too early";
        world.update(0.05);
        if (immediateDamageEvents.received != 4 || immediateDamageEvents.totalDamage != 34)
            throw "An offset-two event was not delivered on the requested tick";
        if (secondDamageEvents.received != 4 || secondDamageEvents.totalDamage != 34)
            throw "Independent event reader cursors diverged";

        final filteredEvents = new FilteredEventSystem(world);
        filteredEvents.attachTo( world.activeSystems );
        final missingPosition = world.spawn();
        final staleEntity = world.spawn();
        final staleHandle = world.makeHandle(staleEntity);
        world.despawn(staleEntity);
        world.send(new EntityEvent(world.makeHandle(moving), 5), 1);
        world.send(new EntityEvent(world.makeHandle(sleeping), 7), 1);
        world.send(new EntityEvent(world.makeHandle(missingPosition), 11), 1);
        world.send(new EntityEvent(staleHandle, 13), 1);
        world.send(new EntityEvent(wrongGeneration, 17), 1);
        world.update(0.01);
        world.update(0.01);
        if (filteredEvents.received != 1 || filteredEvents.value != 5
            || filteredEvents.lastEntity != moving || filteredEvents.lastPosition != world.get(moving, Position))
            throw "Component-filtered entity event dispatch failed";

        final faultList = new SystemList(world, "FaultIsolation");
        final faulting = new FaultingSystem(world);
        final recovery = new RecoverySystem(world);
        faultList.add(faulting).add(recovery);
        world.activeSystems.add(faultList);
        world.update(0.01);
        if (!world.hasUpdateErrors || world.updateErrors.length != 1)
            throw "System error was not captured";
        final systemError = world.updateErrors[0];
        if (systemError.systemName != "FaultingSystem"
            || systemError.systemListName != "FaultIsolation"
            || systemError.deltaTime != 0.01
            || systemError.step != 0.01
            || recovery.updates != 1)
            throw "System error context or isolation was incorrect";
        world.update(0.01);
        if (world.hasUpdateErrors || recovery.updates != 2 || faulting.attempts != 2)
            throw "System errors were not reset on the next update";

        moving.despawn(world);
        if (moving.exists(world))
            throw "Despawned entity is still alive";
		if ( world.isHandleValid( movingHandle ) )
			throw "Despawned handle remained valid";

		if ( world.removeResource( IGameConfig ) != config || world.hasResource( IGameConfig ) )
			throw "Typed resource removal failed";
		final missingResourceSystem = new ResourceSystem( world );
		var missingResourceRejected = false;
		try missingResourceSystem.attachTo( world.activeSystems ) catch ( error:haxe.Exception ) {
			missingResourceRejected = error.message.indexOf( "IGameConfig" ) >= 0;
		}
		if ( !missingResourceRejected || missingResourceSystem.lifecycleState != Inactive
			|| missingResourceSystem.parent != null
			|| world.activeSystems.find( ResourceSystem ) != null )
			throw "Missing automatic resource did not reject system activation";

		// Typed call sites can create channels without a pre-registered factory.
		final lateEventBus = new bevy.EventBus();
		final lateEventId = bevy.EventCatalog.factoryCount();
		final lateEventChannel : bevy.EventChannel<DamageEvent> =
			cast lateEventBus.channelUntyped(
				lateEventId,
				function() : bevy.IEventChannel
					return new bevy.EventChannel<DamageEvent>()
			);
		lateEventChannel.emit( new DamageEvent( 42 ), 0 );
		if ( lateEventChannel.current[0].amount != 42 )
			throw "Late event factory synchronization failed";

		final worldClosingSystem = new LifecycleSystem( world );
		worldClosingSystem.attachTo( world.activeSystems );
		world.close();
		if ( worldClosingSystem.log.join( "," )
			!= "activate,stop:WorldClosing,cleanup-second,cleanup-first" )
			throw 'World closing lifecycle failed: ${worldClosingSystem.log}';

		// Macro IDs are cached independently in every native world.
		final lateWorld = new World();
		final lateComponent = lateWorld.registerComponent( 10000, "LateRegisteredProbe", false );
		if ( lateWorld.registerComponent( 10000, "LateRegisteredProbe", false ) != lateComponent )
			throw "Integer component registration was not stable";
		final lateEntity = lateWorld.spawn();
		final lateValue = { value: 42 };
		lateWorld.insertDynamic( lateEntity, lateComponent, lateValue );
		final lateQuery = new bevy.QueryBase(
			lateWorld,
			[lateComponent],
			["LateRegisteredProbe"],
			[],
			[]
		);
		if ( lateQuery.length != 1
			|| lateWorld.getDynamic( lateEntity, lateComponent ) != lateValue
			|| lateWorld.componentsOf( lateEntity ).length != 1 )
			throw "Late component registration synchronization failed";
		lateWorld.close();
        trace("Bridge sample passed");
    }

	static function checkSystemPausing() : Void {

		final world = new World();
		final list = SystemList.atRate( world, 4 );
		final pulse = new PulseSystem( world );
		final events = new DamageEventSystem( world );
		final lifecycleEvents = [];
		final subscription = pulse.observeLifecycle( lifecycleEvents.push );
		pulse.disable();
		list.add( pulse ).add( events );
		if ( pulse.parent != list || pulse.lifecycleState != Inactive )
			throw "A child of a detached list started early";

		list.attachTo( world.activeSystems );
		world.send( new DamageEvent( 3 ) );
		world.update( 0.375 );
		if ( pulse.ticks != 0 || pulse.lifecycleState != Active || !pulse.lifetime.open )
			throw "A disabled system ran or lost its activation";
		if ( events.received != 1 )
			throw "Disabling a system paused its sibling";

		list.disable();
		world.send( new DamageEvent( 1 ) );
		world.update( 1 );
		if ( events.received != 1 || list.clock.time != 0.125 )
			throw "A disabled list ran its children or advanced its clock";

		list.enable();
		world.update( 0.125 );
		if ( pulse.enabled || pulse.ticks != 0 || events.received != 1 )
			throw "Enabling a list changed local settings or replayed an expired event";

		pulse.enable();
		world.activeSystems.disable();
		world.update( 1 );
		world.activeSystems.enable();
		world.send( new DamageEvent( 2 ) );
		world.update( 0.25 );
		if ( pulse.ticks != 1 || pulse.elapsed != 0.25 || events.received != 2 || events.totalDamage != 5
			|| lifecycleEvents.length != 1 || !lifecycleEvents[0].match( Started ) )
			throw "Resuming updates changed lifecycle, timing, or event delivery";

		subscription.unsubscribe();
		world.close();
	}
}
