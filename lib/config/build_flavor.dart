/// Build identity shared by the app's local and cloud data layers.
/// Experimental builds must pass --dart-define=DEBT_EXPERIMENTAL_BUILD=true.
const bool kIsExperimentalBuild = bool.fromEnvironment(
  'DEBT_EXPERIMENTAL_BUILD',
  defaultValue: false,
);
