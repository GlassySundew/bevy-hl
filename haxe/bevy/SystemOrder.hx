package bevy;

@:noCompletion
enum SystemOrder {
	Before( type : Class<System> );
	After( type : Class<System> );
}
