//! File sorter library.
//!
//! The public surface is intentionally small:
//! - `Config` loads/saves the sorter configuration as JSON.
//! - `sortOnce` performs one scan of the work directory.
//! - `watch` polls the work directory in a loop (run it on a worker thread).
//! - `PresetStore` manages named configurations under the user config dir.

const std = @import("std");

pub const config = @import("config.zig");
pub const preset = @import("preset.zig");
pub const sorter = @import("sorter.zig");

pub const Config = config.Config;
pub const Rule = Config.Rule;
pub const RuleSpec = Config.RuleSpec;

pub const PresetStore = preset.Store;
pub const defaultPresetDir = preset.defaultDir;
pub const validatePresetName = preset.validateName;

pub const Match = sorter.Match;
pub const SortStats = sorter.Stats;
pub const SortOptions = sorter.Options;
pub const SortEvent = sorter.Event;
pub const SortObserver = sorter.Observer;
pub const WatchOptions = sorter.WatchOptions;
pub const WatchStats = sorter.WatchStats;
pub const matchFileName = sorter.matchFileName;
pub const ensureDirectories = sorter.ensureDirectories;
pub const sortOnce = sorter.sortOnce;
pub const watch = sorter.watch;
pub const default_interval = sorter.default_interval;

test {
    _ = @import("config.zig");
    _ = @import("preset.zig");
    _ = @import("sorter.zig");
    _ = std;
}
