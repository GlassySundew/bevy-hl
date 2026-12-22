package bevy;

/** Copies managed-mode values whose layouts the read-only macro proved pointer-free. */
@:noCompletion
class ReadOnlyStruct {

	@:hlNative( "?std", "type_data_size" )
	static function dataSize( type : hl.Type ) : Int {

		return -1;
	}

	static inline function copy<T>( value : T ) : T {

		// The typed value points to the struct payload. Its validated layout has
		// no references that need tracing in the copy's byte storage.
		final bytes : hl.Bytes = hl.Api.unsafeCast( value );
		if ( bytes == null )
			throw "Cannot call a method on a null read-only struct";
		final size = getSize( hl.Type.get( value ) );
		return hl.Api.unsafeCast( bytes.sub( 0, size ) );
	}

	static function getSize( type : hl.Type ) : Int {

		if ( !hl.Api.isPrimLoaded( dataSize ) )
			throw "Read-only struct methods require HashLink struct size support";
		final size = dataSize( type );
		if ( size < 0 )
			throw "Cannot copy read-only struct method receiver";
		return size;
	}
}

