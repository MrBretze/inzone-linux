import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts

ColumnLayout {
    id: page
    objectName: "soundPage"
    required property var app
    property var equalizerDraft: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    property bool equalizerDirty: false
    property bool equalizerSubmitting: false
    property bool presetSubmitting: false
    readonly property var frequencies: ["31.5", "63", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]
    readonly property var presetIds: Object.keys(app.state.presets || {})
    spacing: 16
    function loadEqualizer() {
        equalizerDraft = app.options.eq ? app.options.eq.slice() : [0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
        equalizerDirty = false;
    }
    function changeBand(index, value) {
        var next = equalizerDraft.slice();
        next[index] = Math.round(value);
        equalizerDraft = next;
        equalizerDirty = true;
    }
    Connections {
        target: page.app
        function onSelectedProfileIdChanged() { page.loadEqualizer(); }
        function onOptionsChanged() { if (!page.equalizerDirty && !page.equalizerSubmitting && !page.presetSubmitting) page.loadEqualizer(); }
    }
    Connections {
        target: page.app.backend
        function onBusyChanged() {
            if (page.app.backend.busy || (!page.equalizerSubmitting && !page.presetSubmitting)) return;
            if (page.app.backend.errorMessage.length === 0) page.loadEqualizer();
            page.equalizerSubmitting = false;
            page.presetSubmitting = false;
        }
    }
    Component.onCompleted: loadEqualizer()

    Surface {
        objectName: "soundProfilePanel"
        theme: page.app.theme
        Layout.fillWidth: true
        contentItem: ColumnLayout {
            spacing: 20
            SectionHeading { theme: page.app.theme; title: "Sound profile"; Layout.fillWidth: true }
            RowLayout {
                Layout.fillWidth: true
                spacing: 12
                ChoiceBox {
                    theme: page.app.theme
                    id: profilePicker
                    objectName: "profileSelector"
                    Layout.fillWidth: true
                    model: page.app.profiles
                    textRole: "name"
                    valueRole: "id"
                    currentIndex: page.app.profiles.findIndex(function(profile) { return profile.id === page.app.selectedProfileId; })
                    enabled: page.app.canChange && count > 0
                    Accessible.name: "Sound profile"
                    onActivated: page.app.selectedProfileId = currentValue
                }
                ActionButton { theme: page.app.theme; objectName: "applyProfileButton"; text: "Apply profile"; primary: true; enabled: page.app.canChange && page.app.selectedProfile !== null; onClicked: page.app.invoke("ActivateProfile", page.app.selectedProfileId, "", 0) }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Text { textFormat: Text.PlainText; text: page.app.selectedProfile ? (page.app.selectedProfile.built_in ? "Built-in profile" : "Custom profile") : "No profiles available"; color: page.app.theme.secondaryText; font.pixelSize: 12; Layout.fillWidth: true }
                ActionButton { theme: page.app.theme; text: "Create profile"; subtle: true; enabled: page.app.canChange && page.app.selectedProfile !== null; onClicked: page.app.openProfileDialog(false) }
                ActionButton { theme: page.app.theme; text: "Rename"; subtle: true; enabled: page.app.canChange && page.app.selectedProfile !== null && !page.app.selectedProfile.built_in; onClicked: page.app.openProfileDialog(true) }
                ActionButton { theme: page.app.theme; text: "Delete"; subtle: true; destructive: true; enabled: page.app.canChange && page.app.selectedProfile !== null && !page.app.selectedProfile.built_in; onClicked: page.app.confirmDeleteProfile() }
            }
        }
    }

    Surface {
        theme: page.app.theme
        objectName: "equalizerPanel"
        visible: page.app.selectedProfile !== null
        Layout.fillWidth: true
        contentItem: ColumnLayout {
            spacing: 20
            RowLayout {
                Layout.fillWidth: true
                SectionHeading { theme: page.app.theme; title: "Equalizer"; Layout.fillWidth: true }
                VerifiedSwitch { theme: page.app.theme; backend: page.app.backend; text: "Enabled"; reportedChecked: page.app.options.eq_enable === true; enabled: page.app.canChange && page.app.selectedProfile !== null; Accessible.name: "Enable equalizer"; onToggled: page.app.changeOption("eq_enable", checked) }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: 12
                ChoiceBox {
                    theme: page.app.theme
                    id: presetPicker
                    Layout.fillWidth: true
                    model: page.presetIds.map(function(identifier) { return page.app.state.presets[identifier]; })
                    enabled: page.app.canChange && count > 0
                    Accessible.name: "Sony sound preset"
                }
                ActionButton { theme: page.app.theme; text: "Use Sony preset"; enabled: page.app.canChange && page.app.selectedProfile !== null && presetPicker.currentIndex >= 0; onClicked: { page.presetSubmitting = true; page.app.invoke("ApplyPreset", page.app.selectedProfileId, page.presetIds[presetPicker.currentIndex], 0); } }
            }
            Rectangle {
                id: chart
                objectName: "equalizerChart"
                Layout.fillWidth: true
                implicitHeight: 188
                radius: 9
                color: page.app.theme.surface
                border.color: page.app.theme.border
                readonly property int bandMargin: 28
                readonly property int plotMargin: bandMargin + 10
                Item {
                    anchors { fill: parent; topMargin: chart.plotMargin; bottomMargin: chart.plotMargin; leftMargin: 8; rightMargin: 12 }
                    Repeater {
                        model: [12, 6, 0, -6, -12]
                        delegate: Item {
                            required property int index
                            required property int modelData
                            width: parent.width
                            y: index * parent.height / 4
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                width: 25; horizontalAlignment: Text.AlignRight
                                text: modelData > 0 ? "+" + modelData : String(modelData)
                                textFormat: Text.PlainText; color: page.app.theme.secondaryText; font.pixelSize: 10
                            }
                            Rectangle {
                                x: 32; width: parent.width - x; height: 1
                                color: modelData === 0 ? page.app.theme.controlBorder : page.app.theme.border
                            }
                        }
                    }
                }
                RowLayout {
                    anchors { fill: parent; leftMargin: 40; rightMargin: 12 }
                    spacing: 0
                    Repeater {
                        model: page.frequencies
                        delegate: Item {
                            required property int index
                            required property string modelData
                            Layout.fillWidth: true; Layout.preferredWidth: 1; Layout.fillHeight: true
                            Text {
                                anchors.top: parent.top; anchors.topMargin: 8; anchors.horizontalCenter: parent.horizontalCenter
                                text: (page.equalizerDraft[index] > 0 ? "+" : "") + page.equalizerDraft[index]
                                textFormat: Text.PlainText; color: page.app.theme.accentText; font.pixelSize: 12; font.weight: Font.DemiBold
                            }
                            AudioSlider {
                                objectName: "equalizerBand" + index
                                theme: page.app.theme; orientation: Qt.Vertical
                                anchors { top: parent.top; bottom: parent.bottom; horizontalCenter: parent.horizontalCenter; topMargin: chart.bandMargin; bottomMargin: chart.bandMargin }
                                width: Math.min(36, parent.width)
                                from: -12; to: 12; fillOrigin: 0; stepSize: 1
                                value: page.equalizerDraft[index]
                                enabled: page.app.canChange && page.app.selectedProfile !== null
                                Accessible.name: modelData + " Hz equalizer gain in decibels"
                                onMoved: page.changeBand(index, value)
                            }
                            Text {
                                anchors.bottom: parent.bottom; anchors.bottomMargin: 8; anchors.horizontalCenter: parent.horizontalCenter
                                text: modelData; textFormat: Text.PlainText; color: page.app.theme.secondaryText; font.pixelSize: 11
                            }
                        }
                    }
                }
            }
            RowLayout {
                Layout.fillWidth: true
                Text { textFormat: Text.PlainText; text: page.equalizerDirty ? "Unsaved equalizer changes" : "Frequency (Hz) · Gain (dB)"; color: page.app.theme.secondaryText; font.pixelSize: 12; Layout.fillWidth: true }
                ActionButton { theme: page.app.theme; objectName: "equalizerDiscardButton"; text: "Discard"; subtle: true; visible: page.equalizerDirty; enabled: page.app.canChange; onClicked: page.loadEqualizer() }
                ActionButton { theme: page.app.theme; text: "Reset bands"; subtle: true; enabled: page.app.canChange && page.app.selectedProfile !== null; onClicked: { page.equalizerDraft = [0,0,0,0,0,0,0,0,0,0]; page.equalizerDirty = true; } }
                ActionButton { theme: page.app.theme; objectName: "equalizerApplyButton"; text: "Apply equalizer"; primary: true; enabled: page.app.canChange && page.equalizerDirty; onClicked: { page.equalizerSubmitting = true; page.app.invoke("SetProfileOptions", page.app.selectedProfileId, JSON.stringify({eq: page.equalizerDraft, eq_enable: true}), 0); } }
            }
        }
    }

    Surface {
        theme: page.app.theme
        visible: page.app.selectedProfile !== null
        Layout.fillWidth: true
        contentItem: ColumnLayout {
            spacing: 20
            SectionHeading { theme: page.app.theme; title: "Sound processing"; description: "Settings for " + page.app.profileName(page.app.selectedProfileId); Layout.fillWidth: true }
            SettingRow {
                theme: page.app.theme
                Layout.fillWidth: true
                visible: page.app.selectedProfile !== null && page.app.selectedProfile.template !== "voice"
                         && framePicker.choices.length > 0 && framePicker.reportedIndex >= 0
                title: "Game playback frames"
                description: "Lower values reduce delay. If audio crackles, choose a larger block. Changes apply immediately."
                VerifiedChoiceBox {
                    id: framePicker
                    objectName: "playbackFrames"
                    theme: page.app.theme
                    backend: page.app.backend
                    Layout.preferredWidth: 210
                    Accessible.name: "Game playback frames at 48 kHz"
                    readonly property var choices: page.app.state.playback_frame_choices || []
                    model: choices.map(function(frames) {
                        var suffix = frames === page.app.state.default_playback_frames ? " (default)"
                                   : frames === 32 ? " (experimental)" : "";
                        return frames + " · " + (frames / 48).toFixed(2) + " ms" + suffix;
                    })
                    reportedIndex: choices.indexOf(page.app.options.playback_frames)
                    enabled: page.app.canChange && reportedIndex >= 0
                    onActivated: function(index) {
                        if (index !== reportedIndex && index >= 0 && index < choices.length)
                            page.app.changeOption("playback_frames", choices[index]);
                    }
                }
            }
            SettingRow {
                theme: page.app.theme; title: "Dynamic range compression"; description: "Reduce the difference between quiet and loud sounds."; Layout.fillWidth: true
                VerifiedChoiceBox {
                    backend: page.app.backend; theme: page.app.theme; model: ["Off", "Low", "High"]; reportedIndex: page.app.options.drc === undefined ? -1 : page.app.options.drc; enabled: page.app.canChange && page.app.selectedProfile !== null; Accessible.name: "Dynamic range compression"; onActivated: page.app.changeOption("drc", currentIndex); Layout.preferredWidth: 160 }
            }
            SettingRow {
                theme: page.app.theme; title: "Automatic output level"; description: "Keep playback loudness more consistent."; Layout.fillWidth: true
                VerifiedSwitch { theme: page.app.theme; backend: page.app.backend; reportedChecked: page.app.options.output_alc === true; enabled: page.app.canChange && page.app.selectedProfile !== null; Accessible.name: "Automatic output level"; onToggled: page.app.changeOption("output_alc", checked) }
            }
            SettingRow {
                theme: page.app.theme; title: "Sound mode"; Layout.fillWidth: true
                VerifiedChoiceBox {
                    backend: page.app.backend; theme: page.app.theme; model: ["Standard", "Immersive"]; reportedIndex: page.app.options.sound_mode === "immersive" ? 1 : 0; enabled: page.app.canChange && page.app.selectedProfile !== null; Accessible.name: "Sound mode"; onActivated: page.app.changeOption("sound_mode", currentIndex === 1 ? "immersive" : "standard"); Layout.preferredWidth: 160 }
            }
            SettingRow {
                theme: page.app.theme; title: "Base equalization"; description: "Apply the profile’s underlying frequency response."; Layout.fillWidth: true
                VerifiedSwitch { theme: page.app.theme; backend: page.app.backend; reportedChecked: page.app.options.base_eq === true; enabled: page.app.canChange && page.app.selectedProfile !== null; Accessible.name: "Base equalization"; onToggled: page.app.changeOption("base_eq", checked) }
            }
            SettingRow {
                theme: page.app.theme; title: "Spatial audio response"; description: "Personalized requires a previously imported HRTF."; Layout.fillWidth: true
                VerifiedChoiceBox {
                    backend: page.app.backend; theme: page.app.theme; model: ["Standard", "Personalized"]; reportedIndex: page.app.options.hrtf === "personal" ? 1 : 0; enabled: page.app.canChange && page.app.selectedProfile !== null; Accessible.name: "Spatial audio response"; onActivated: page.app.changeOption("hrtf", currentIndex === 1 ? "personal" : "standard"); Layout.preferredWidth: 160 }
            }
        }
    }
    Surface {
        theme: page.app.theme
        Layout.fillWidth: true
        contentItem: ColumnLayout {
            spacing: 20
            SectionHeading { theme: page.app.theme; title: "Output volume"; description: "Adjust the Game and Chat playback channels."; Layout.fillWidth: true }
            HostVolume { app: page.app; title: "Game"; field: "game_volume"; Layout.fillWidth: true }
            HostVolume { app: page.app; title: "Chat"; field: "chat_volume"; Layout.fillWidth: true }
            Repeater { model: page.app.fields(["game_chat", "headphone_volume"]); delegate: DeviceField { required property var modelData; app: page.app; field: modelData; Layout.fillWidth: true } }
        }
    }
}
