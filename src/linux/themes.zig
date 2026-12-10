/// Terminal themes bundled into the GTK build, each a themes/ JSON file.
/// Settings persist theme indexes: 0 is the built-in Rasmus, then these in
/// order, matching settings.c. Add new themes at the end.
pub const names = [_][]const u8{
    "fluent-light",    "fluent-dark",       "campbell",         "campbell-light",
    "ottosson-light",  "ottosson-dark",     "solarized-dark",   "merino-light",
    "alpine-milk",     "buttercream-diner", "coastal-linen",    "nocturne-rose",
    "oxblood-library", "petrol-lagoon",     "phosphor-archive", "polar-aurora",
};
