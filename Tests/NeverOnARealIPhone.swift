// The tests empty memories, notes, the action log and keys of the app they run in.
#if !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
#error("These tests erase what Alfred knows. Run them in a simulator, never on your own iPhone.")
#endif
