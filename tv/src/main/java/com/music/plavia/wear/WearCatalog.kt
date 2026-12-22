package com.music.plavia.wear

/**
 * The TV app's stand-in for the phone's watch catalog
 * (app/src/main/java/.../wear/WearCatalog.kt). TV compiles the phone sources
 * except files it replaces at the same path; this keeps the catalog — and
 * WearProtocol, which TV does not carry — out of the TV build.
 */
internal object WearCatalog
