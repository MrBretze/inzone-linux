import QtQuick

QtObject {
    required property bool dark
    required property bool highContrast
    readonly property SystemPalette system: SystemPalette { colorGroup: SystemPalette.Active }
    readonly property color background: highContrast ? system.window : dark ? "#171b28" : "#eff2f8"
    readonly property color sidebar: highContrast ? system.window : dark ? "#161925" : "#f8f9fd"
    readonly property color navigationGlass: Qt.alpha(sidebar, dark ? 0.66 : 0.72)
    readonly property color workspaceGlass: Qt.alpha(background, dark ? 0.74 : 0.80)
    readonly property color glassSecondaryText: dark ? "#d5dced" : "#35425b"
    readonly property color surface: highContrast ? system.base : dark ? "#232938" : "#ffffff"
    readonly property color text: highContrast ? system.text : dark ? "#f1f3fc" : "#192339"
    readonly property color secondaryText: highContrast ? system.text : dark ? "#b5bfd4" : "#4d5b73"
    readonly property color disabledText: highContrast ? system.text : dark ? "#9ba6ba" : "#626d82"
    readonly property color border: highContrast ? system.windowText : dark ? "#3b4254" : "#d3dbe8"
    readonly property color controlBorder: highContrast ? system.text : dark ? "#768298" : "#7c879a"
    readonly property color control: highContrast ? system.button : dark ? "#303747" : "#f9faff"
    readonly property color hover: highContrast ? system.button : dark ? "#394258" : "#e7ebf8"
    readonly property color pressed: highContrast ? system.button : dark ? "#414b63" : "#dce2f2"
    readonly property color disabledSurface: highContrast ? system.window : dark ? "#272d3c" : "#edf0f6"
    readonly property color accent: highContrast ? system.highlight : dark ? "#b0beff" : "#485bb5"
    readonly property color accentHover: highContrast ? system.highlight : dark ? "#c3cdff" : "#3c4e9f"
    readonly property color accentPressed: highContrast ? system.highlight : dark ? "#98aafa" : "#34438b"
    readonly property color accentForeground: highContrast ? system.highlightedText : dark ? "#1a244e" : "#ffffff"
    readonly property color accentText: highContrast ? system.text : dark ? "#bcc8ff" : "#384c9e"
    readonly property color accentSurface: highContrast ? system.base : dark ? "#333d60" : "#e3e9ff"
    readonly property color track: highContrast ? system.text : dark ? "#68748c" : "#8591a8"
    readonly property color focus: highContrast ? system.windowText : dark ? "#e0e6ff" : "#223b98"
    readonly property color danger: highContrast ? system.text : dark ? "#ffb7bc" : "#982c3a"
    readonly property color errorSurface: highContrast ? system.base : dark ? "#482b36" : "#fff0f1"
    readonly property color success: highContrast ? system.text : dark ? "#84dec2" : "#14775f"
    readonly property color materialTint: Qt.alpha(surface, dark ? 0.82 : 0.86)
    readonly property color materialFallback: surface
}
