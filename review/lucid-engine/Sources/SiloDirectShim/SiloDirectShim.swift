// This target only carries VDC.framework, the Silo direct-connection engine,
// into the SiloDirect product: SwiftPM offers a binary target to an app only
// through a target of the package. It has no code. Do not link the product:
// copy VDC.framework into the app and load it with dlopen (see README.md).
