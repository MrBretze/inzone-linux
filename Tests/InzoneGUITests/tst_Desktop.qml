import QtQuick
import QtQuick.Window
import QtQuick.Controls.Basic
import QtTest
import "../../gui/qml" as Gui

TestCase {
    id: testCase
    name: "InzoneDesktop"
    property var desktop: null

    QtObject {
        id: mockBackend
        property string stateJSON: "{}"
        property bool connected: true
        property bool busy: false
        property bool refreshing: false
        property string errorMessage: ""
        property string notice: ""
        property var calls: []
        property string setupStage: "idle"
        property string setupDetail: ""
        property string systemRepairStage: "idle"
        property string systemRepairDetail: ""
        property int repairRequests: 0
        function checkSystemFiles() {}
        function repairSystemFiles() { repairRequests++; systemRepairStage = "running"; }
        property var setupCalls: []
        property bool existingSetup: false
        function startSetup(path, confirmed) {
            setupCalls = setupCalls.concat([{path: path, confirmed: confirmed}]);
            setupStage = existingSetup && !confirmed ? "confirm" : "running";
        }
        function dismissSetupConfirmation() { setupStage = "idle"; }
        property string bundleStage: "none"
        property string bundleDetail: ""
        property string bundleVersion: "0.2.0"
        property bool bundleManaged: false
        property string updateStage: "unavailable"
        property string updateVersion: ""
        property string updateNotes: ""
        property string updateURL: ""
        property string updatePublished: ""
        property string updateDetail: ""
        property bool updateAutomatic: true
        property string updateKind: "package"
        property int updateChecks: 0
        property var skippedVersions: []
        property var automaticChanges: []
        function checkForUpdates() { updateChecks++; updateStage = "checking"; }
        function skipUpdate() { skippedVersions = skippedVersions.concat([updateVersion]); updateStage = "skipped"; }
        function setUpdateAutomatic(enabled) { automaticChanges = automaticChanges.concat([enabled]); updateAutomatic = enabled; }
        property bool openSetupOnStart: false
        property int installRequests: 0
        property int launchRequests: 0
        function installBundle() { installRequests++; bundleStage = "running"; }
        function launchInstalled() { launchRequests++; return false; }
        function installerDirectory(path) {
            return JSON.stringify({path: "/tmp", parent: "/", entries: [{name: "INZONE Hub.exe", path: "/tmp/INZONE Hub.exe", directory: false}]});
        }
        function refresh() {}
        function poll() {}
        function dismissMessage() { errorMessage = ""; notice = ""; }
        function invoke(method, first, second, value) {
            calls = calls.concat([{method: method, first: first, second: second, value: value}]);
            errorMessage = "";
            busy = true;
        }
    }
    Component { id: desktopComponent; Gui.Main { backend: mockBackend } }

    function fixture() {
        function options() {
            return {eq: [0,0,0,0,0,0,0,0,0,0], eq_enable: false, drc: 0,
                    output_alc: false, mic_agc: false, hrtf: "standard",
                    sound_mode: "standard", base_eq: true, playback_frames: 64};
        }
        return {version: 1, active_profile: "balanced",
                playback_frame_choices: [32,64,128,256,512], default_playback_frames: 64,
                profiles: [{id: "balanced", name: "Balanced", built_in: true, options: options()},
                           {id: "music", name: "Music", built_in: true, options: options()}],
                device: {connected: true, fields: {anc: 0, ambient_level: 4, voice_focus: 0}},
                device_fields: [{name: "anc", label: "Noise control", values: [0,1,2], labels: ["Off","Noise cancelling","Ambient sound"]},
                                {name: "ambient_level", label: "Ambient level", values: [1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20], labels: []},
                                {name: "voice_focus", label: "Voice focus", values: [0,1], labels: ["Off","On"]}],
                host_levels: {game_volume: 60, chat_volume: 50, mic_volume: 70, mic_mute: false},
                presets: {flat: "Flat"}, automation: {enabled: false, rules: []}};
    }
    function verifyRendered(item) {
        // An idle Wayland window presents a new frame only after an update is requested.
        desktop.update();
        verify(waitForRendering(item));
    }
    function init() {
        mockBackend.busy = false;
        mockBackend.refreshing = false;
        mockBackend.connected = true;
        mockBackend.errorMessage = "";
        mockBackend.notice = "";
        mockBackend.calls = [];
        mockBackend.setupCalls = [];
        mockBackend.setupStage = "idle";
        mockBackend.systemRepairStage = "idle";
        mockBackend.systemRepairDetail = "";
        mockBackend.repairRequests = 0;
        mockBackend.existingSetup = false;
        mockBackend.bundleStage = "none";
        mockBackend.bundleDetail = "";
        mockBackend.bundleManaged = false;
        mockBackend.updateStage = "unavailable";
        mockBackend.updateVersion = "";
        mockBackend.updateNotes = "";
        mockBackend.updateURL = "";
        mockBackend.updatePublished = "";
        mockBackend.updateAutomatic = true;
        mockBackend.updateKind = "package";
        mockBackend.updateChecks = 0;
        mockBackend.skippedVersions = [];
        mockBackend.automaticChanges = [];
        mockBackend.installRequests = 0;
        mockBackend.launchRequests = 0;
        mockBackend.stateJSON = JSON.stringify(fixture());
        desktop = desktopComponent.createObject(null);
        verify(desktop !== null);
        desktop.requestActivate();
        tryCompare(desktop, "active", true);
        verifyRendered(desktop.contentItem);
    }
    function cleanup() {
        desktop.close();
        desktop.destroy();
        desktop = null;
        wait(0);
    }
    function findVisualChild(item, name) {
        if (item.objectName === name)
            return item;
        for (var child of item.children) {
            var result = findVisualChild(child, name);
            if (result !== null)
                return result;
        }
        return null;
    }
    function control(name) {
        var result = findChild(desktop, name);
        // Repeater delegates can have a different QObject owner from their visual parent.
        if (result === null)
            result = findVisualChild(desktop.contentItem, name);
        // Popup delegates belong to the overlay visual tree instead of the page content.
        var dialog = findChild(desktop, "dependenciesDialog");
        if (result === null && dialog !== null)
            result = findVisualChild(dialog.parent, name);
        verify(result !== null, "Missing control: " + name);
        return result;
    }
    function revealControl(item) {
        item.forceActiveFocus();
        tryCompare(item, "activeFocus", true);
        var viewport = control("contentScroll").contentItem;
        tryVerify(function() {
            var position = item.mapToItem(viewport, 0, 0);
            return position.y >= 0 && position.y + item.height <= viewport.height;
        });
    }
    function openDependenciesDialog() {
        keyClick(Qt.Key_5, Qt.ControlModifier);
        tryCompare(desktop, "currentPage", 4);
        verifyRendered(desktop.contentItem);
        var button = control("aboutDependenciesButton");
        revealControl(button);
        verifyRendered(desktop.contentItem);
        verify(button.enabled);
        mouseClick(button);
        var dialog = control("dependenciesDialog");
        tryCompare(dialog, "visible", true);
        tryCompare(control("dependencyFilter"), "activeFocus", true);
        return dialog;
    }
    function verifyDialogFitsWindow(dialog) {
        verify(dialog.width > 0 && dialog.height > 0);
        verify(dialog.x >= 0 && dialog.x + dialog.width <= desktop.width);
        verify(dialog.y >= 0 && dialog.y + dialog.height <= desktop.height);
    }
    function test_primaryActionTextFollowsThePalette() {
        let button = control("applyProfileButton");
        desktop.highContrast = false;
        desktop.darkMode = false;
        compare(button.foreground, "#ffffff");
        desktop.darkMode = true;
        compare(button.foreground, "#1a244e");
    }
    function openSettings() {
        mouseClick(control("navigation5"));
        tryCompare(desktop, "currentPage", 5);
        tryCompare(control("settingsPage"), "visible", true);
        verifyRendered(desktop.contentItem);
    }
    function test_settingsGroupsSetupAndAppearanceWithoutService() {
        mockBackend.connected = false;
        verify(!control("setupButton").visible);
        verify(!control("appearanceMode").visible);
        keyClick(Qt.Key_6, Qt.ControlModifier);
        tryCompare(desktop, "currentPage", 5);
        verify(control("setupButton").visible && control("setupButton").enabled);
        verify(control("appearanceMode").visible && control("appearanceMode").enabled);
        verify(!control("headsetSummary").visible);
        verify(!control("refreshButton").visible);
        keyClick(Qt.Key_1, Qt.ControlModifier);
        tryCompare(desktop, "currentPage", 0);
        verify(!control("settingsPage").visible);
        compare(mockBackend.calls.length, 0);
    }
    function test_soundAndHeadsetShareSurfaceColors() {
        for (var mode of ["light", "dark"]) {
            desktop.appearanceMode = mode;
            desktop.highContrast = false;
            desktop.currentPage = 0;
            var surface = desktop.theme.surface;
            compare(control("headsetSummary").background.color, surface);
            compare(control("soundProfilePanel").background.color, surface);
            compare(control("equalizerPanel").background.color, surface);
            compare(control("equalizerChart").color, surface);
            desktop.currentPage = 2;
            compare(control("noiseControlPanel").background.color, surface);
        }
    }
    function test_appearanceChangesOnlyTheWindow() {
        openSettings();
        var appearance = control("appearanceMode");
        compare(appearance.currentIndex, 0);
        appearance.currentIndex = 2;
        appearance.activated(2);
        tryCompare(desktop, "darkMode", true);
        revealControl(control("reduceTransparencyAction"));
        mouseClick(control("reduceTransparencyAction"));
        tryCompare(desktop, "reduceTransparency", true);
        compare(control("headerMaterial").effectEnabled, false);
        appearance.currentIndex = 1;
        appearance.activated(1);
        tryCompare(desktop, "darkMode", false);
        compare(mockBackend.calls.length, 0);
    }
    function test_desktopBackdropFollowsTheRendererAndAccessibilitySettings() {
        let navigation = control("navigationRail");
        let workspace = control("workspaceBackground");
        let nativeGlass = Qt.platform.pluginName.startsWith("wayland")
            && navigation.GraphicsInfo.shaderType === GraphicsInfo.RhiShader;
        desktop.highContrast = false;
        desktop.appearanceMode = "dark";
        function alphaMatches(translucent) {
            let frame = grabImage(desktop.contentItem);
            let scale = frame.width / desktop.contentItem.width;
            let y = Math.floor(frame.height * 0.6);
            let railAlpha = frame.alpha(Math.floor(10 * scale), y);
            let gutter = workspace.mapToItem(desktop.contentItem, 4, 0).x;
            let workspaceAlpha = frame.alpha(Math.floor(gutter * scale), y);
            if (!translucent)
                return railAlpha === 255 && workspaceAlpha === 255;
            return railAlpha > 0 && railAlpha < workspaceAlpha && workspaceAlpha < 255
                && Math.abs(railAlpha - desktop.theme.navigationGlass.a * 255) < 2
                && Math.abs(workspaceAlpha - desktop.theme.workspaceGlass.a * 255) < 2;
        }
        compare(desktop.desktopTransparency, nativeGlass);
        tryVerify(function() { return alphaMatches(nativeGlass); });
        desktop.reduceTransparency = true;
        tryVerify(function() { return alphaMatches(false); });
        desktop.reduceTransparency = false;
        desktop.highContrast = true;
        tryVerify(function() { return alphaMatches(false); });
        desktop.highContrast = false;
        desktop.appearanceMode = "light";
        tryVerify(function() { return alphaMatches(nativeGlass); });
    }
    function test_highContrastUsesAnOpaqueHeader() {
        desktop.highContrast = true;
        compare(control("headerMaterial").effectEnabled, false);
        compare(desktop.theme.highContrast, true);
    }
    function test_batteryMeterUsesOnlyValidConnectedReadings() {
        var meter = control("batteryMeter");
        verify(!meter.visible);
        var state = fixture();
        state.device.battery = {percent: 0};
        mockBackend.stateJSON = JSON.stringify(state);
        tryCompare(meter, "visible", true);
        compare(meter.value, 0);
        state.device.battery.percent = 76;
        mockBackend.stateJSON = JSON.stringify(state);
        tryCompare(meter, "value", 76);
        state.device.connected = false;
        mockBackend.stateJSON = JSON.stringify(state);
        tryCompare(meter, "visible", false);
    }
    function test_automaticSetupWithAnEmptyPathRequiresConsentToUpdate() {
        mockBackend.connected = false;
        mockBackend.existingSetup = true;
        openSettings();
        mouseClick(control("setupButton"));
        tryCompare(control("setupDialog"), "opened", true);
        compare(control("installerPath").text, "");
        verify(control("startSetupButton").enabled, "Automatic setup must be available before a file is selected.");
        mouseClick(control("startSetupButton"));
        tryCompare(control("confirmSetupDialog"), "opened", true);
        keyClick(Qt.Key_Escape);
        tryCompare(control("confirmSetupDialog"), "visible", false);
        compare(mockBackend.setupCalls.length, 1);
        mouseClick(control("startSetupButton"));
        tryCompare(control("confirmSetupDialog"), "opened", true);
        mouseClick(control("forceSetupButton"));
        compare(mockBackend.setupCalls.length, 3);
        compare(mockBackend.setupCalls[0].path, "");
        verify(!mockBackend.setupCalls[0].confirmed);
        compare(mockBackend.setupCalls[2].path, "");
        verify(mockBackend.setupCalls[2].confirmed);
    }
    function test_systemRepairRequiresAnExplicitRequest() {
        openSettings();
        mouseClick(control("setupButton"));
        tryCompare(control("setupDialog"), "opened", true);
        let repair = control("repairSystemFilesButton");
        verify(!repair.visible);
        mockBackend.systemRepairStage = "required";
        mockBackend.systemRepairDetail = "The system DSP plugin needs repair.";
        tryCompare(repair, "visible", true);
        compare(mockBackend.repairRequests, 0);
        mouseClick(repair);
        compare(mockBackend.repairRequests, 1);
        tryCompare(control("startSetupButton"), "enabled", false);
        compare(mockBackend.setupCalls.length, 0);
    }
    function test_setupRequiresConsentToUpdate() {
        mockBackend.connected = false;
        mockBackend.existingSetup = true;
        openSettings();
        mouseClick(control("setupButton"));
        let dialog = control("setupDialog");
        tryCompare(dialog, "opened", true);
        control("installerPath").text = "/tmp/INZONE Hub.exe";
        mouseClick(control("startSetupButton"));
        let confirmation = control("confirmSetupDialog");
        tryCompare(confirmation, "opened", true);
        compare(mockBackend.setupCalls.length, 1);
        compare(mockBackend.setupCalls[0].confirmed, false);
        keyClick(Qt.Key_Escape);
        tryCompare(confirmation, "visible", false);
        compare(mockBackend.setupCalls.length, 1);
        mouseClick(control("startSetupButton"));
        tryCompare(confirmation, "opened", true);
        mouseClick(control("forceSetupButton"));
        compare(mockBackend.setupCalls.length, 3);
        compare(mockBackend.setupCalls[2].confirmed, true);
        compare(mockBackend.setupCalls[2].path, "/tmp/INZONE Hub.exe");
        verify(!control("startSetupButton").enabled);
    }
    function test_setupFitsMinimumWindowWithALongError() {
        desktop.showNormal();
        desktop.width = 640;
        desktop.height = 360;
        openSettings();
        mouseClick(control("setupButton"));
        let dialog = control("setupDialog");
        tryCompare(dialog, "opened", true);
        mockBackend.setupStage = "error";
        mockBackend.setupDetail = "Cannot open installer. ".repeat(100);
        verifyRendered(desktop.contentItem);
        verifyDialogFitsWindow(dialog);
        let button = control("startSetupButton");
        let location = button.mapToItem(desktop.contentItem, 0, 0);
        verify(location.y >= 0 && location.y + button.height <= desktop.height,
               "Button at " + location.y + " in dialog " + dialog.y + "/" + dialog.height + " exceeds window height " + desktop.height);
    }
    function test_freshSetupUsesSelectedInstallerWithoutConfirmation() {
        openSettings();
        mouseClick(control("setupButton"));
        tryCompare(control("setupDialog"), "opened", true);
        mouseClick(control("browseInstallerButton"));
        tryCompare(control("installerBrowser"), "opened", true);
        tryCompare(control("installerFiles"), "activeFocus", true);
        keyClick(Qt.Key_Return);
        tryCompare(control("installerBrowser"), "visible", false);
        compare(control("installerPath").text, "/tmp/INZONE Hub.exe");
        mouseClick(control("startSetupButton"));
        compare(mockBackend.setupStage, "running");
        compare(mockBackend.setupCalls.length, 1);
        verify(!mockBackend.setupCalls[0].confirmed);
        verify(!control("confirmSetupDialog").visible);
    }
    function test_initialStateDoesNotMutate() {
        compare(desktop.selectedProfileId, "balanced");
        compare(control("profileSelector").currentIndex, 0);
        compare(mockBackend.calls.length, 0);
        mockBackend.stateJSON = JSON.stringify(fixture());
        wait(30);
        compare(mockBackend.calls.length, 0);
    }
    function test_headsetSummaryFollowsTheConnectedEdition() {
        var state = fixture();
        var title = control("headsetName");
        compare(title.text, "INZONE H9 II");
        state.device.device_name = "INZONE H9 II FNATIC Edition";
        mockBackend.stateJSON = JSON.stringify(state);
        tryCompare(title, "text", state.device.device_name);
        state.device.connected = false;
        mockBackend.stateJSON = JSON.stringify(state);
        tryCompare(title, "text", "INZONE H9 II");
    }
    function test_aboutNavigationRemainsAvailableWithoutService() {
        var state = fixture();
        state.device.connected = false;
        state.device_error = "Headset unavailable.";
        state.audio_error = "Audio service unavailable.";
        state.profile_error = "Profile state unavailable.";
        mockBackend.stateJSON = JSON.stringify(state);
        mockBackend.connected = false;
        mockBackend.busy = true;
        mockBackend.errorMessage = "D-Bus request failed.";
        verify(control("connectionWarning").visible);

        var navigation = control("navigation4");
        verify(navigation.enabled);
        mouseClick(navigation);
        tryCompare(desktop, "currentPage", 4);
        verify(control("aboutPage").visible);
        verify(!control("connectionWarning").visible);
        verify(!control("headsetSummary").visible);
        verify(!control("refreshButton").visible);
        compare(control("applicationNameLabel").text, "INZONE Control");
        verify(Qt.application.version.length > 0, "The test runner must provide the application version.");
        compare(control("applicationVersionLabel").text, "Version " + Qt.application.version);
        compare(control("developerNameLabel").text, "Euiseo Cha");
        compare(control("developerEmailLabel").text, "escha@zeroday0619.dev");
        verify(control("developerEmailLabel").readOnly);
        verify(control("licenseLabel").text.indexOf("MIT License") === 0);
        for (var name of ["projectWebsiteButton", "reportIssueButton", "licenseButton", "aboutDependenciesButton"])
            verify(control(name).enabled);

        keyClick(Qt.Key_1, Qt.ControlModifier);
        tryCompare(desktop, "currentPage", 0);
        verify(control("connectionWarning").visible);
        verify(!control("aboutPage").visible);
        keyClick(Qt.Key_5, Qt.ControlModifier);
        tryCompare(desktop, "currentPage", 4);
        verify(control("aboutPage").visible);
        compare(mockBackend.calls.length, 0);
        compare(mockBackend.errorMessage, "D-Bus request failed.");
    }
    function test_aboutLinksFitCompactViewport_data() {
        return [{tag: "light", darkMode: false}, {tag: "dark", darkMode: true}];
    }
    function test_aboutLinksFitCompactViewport(data) {
        desktop.showNormal();
        tryCompare(desktop, "visibility", Window.Windowed);
        verifyRendered(desktop.contentItem);
        desktop.width = 640;
        desktop.height = 360;
        desktop.darkMode = data.darkMode;
        tryCompare(desktop, "width", 640);
        tryCompare(desktop, "height", 360);
        verifyRendered(desktop.contentItem);

        var navigation = control("navigation4");
        var navigationPosition = navigation.mapToItem(desktop.contentItem, 0, 0);
        verify(navigationPosition.y >= 0 && navigationPosition.y + navigation.height <= desktop.height,
               "About navigation must fit inside the compact window.");
        mouseClick(navigation);
        tryCompare(desktop, "currentPage", 4);
        var page = control("aboutPage");
        verifyRendered(page);
        var scroll = control("contentScroll");
        var pagePosition = page.mapToItem(scroll.contentItem, 0, 0);
        verify(pagePosition.x >= 0 && pagePosition.x + page.width <= scroll.width);
        for (var name of ["applicationNameLabel", "applicationVersionLabel", "developerNameLabel",
                          "developerEmailLabel", "licenseLabel"]) {
            var label = control(name);
            var textWidth = name === "developerEmailLabel" ? label.contentWidth : label.paintedWidth;
            verify(textWidth <= label.width + 1, name + " must wrap within its available width.");
        }
        for (var name of ["projectWebsiteButton", "reportIssueButton", "licenseButton", "aboutDependenciesButton"]) {
            var button = control(name);
            verify(button.enabled);
            verify(button.activeFocusOnTab);
            button.forceActiveFocus(Qt.TabFocusReason);
            tryCompare(button, "activeFocus", true);
            tryVerify(function() {
                var position = button.mapToItem(scroll.contentItem, 0, 0);
                return position.x >= 0 && position.x + button.width <= scroll.width &&
                       position.y >= 0 && position.y + button.height <= scroll.height;
            }, 5000, name + " must scroll into view when focused.");
        }
        compare(mockBackend.calls.length, 0);
        compare(page.linkError, "");
    }
    function test_dependencyLicensesRemainAvailableWithoutService() {
        mockBackend.connected = false;
        mockBackend.busy = true;
        mockBackend.errorMessage = "D-Bus request failed.";
        var dialog = openDependenciesDialog();
        var list = control("dependenciesList");
        var bridgeIndex = dialog.components.findIndex(function(component) { return component.id === "qtbridge"; });
        verify(bridgeIndex >= 0, "The catalog must include the linked Qt Bridge component.");
        list.positionViewAtIndex(bridgeIndex, ListView.Beginning);
        tryVerify(function() { return findVisualChild(list, "dependencyLicense-qtbridge") !== null; });
        var button = control("dependencyLicense-qtbridge");
        button.forceActiveFocus(Qt.TabFocusReason);
        tryCompare(button, "activeFocus", true);
        mouseClick(button);
        var licenseDialog = control("dependencyLicenseDialog");
        tryCompare(licenseDialog, "visible", true);
        compare(licenseDialog.component.id, "qtbridge");
        var licenseText = control("dependencyLicenseText");
        verify(licenseText.readOnly);
        verify(licenseText.text.indexOf("GNU GENERAL PUBLIC LICENSE") >= 0);
        verify(licenseText.text.indexOf("GNU LESSER GENERAL PUBLIC LICENSE") >= 0);

        keyClick(Qt.Key_Escape);
        tryCompare(licenseDialog, "visible", false);
        verify(dialog.visible);
        tryCompare(list, "activeFocus", true);
        compare(list.currentIndex, bridgeIndex);
        keyClick(Qt.Key_Return);
        tryCompare(licenseDialog, "visible", true);
        compare(licenseDialog.component.id, "qtbridge");
        mouseClick(control("dependencyLicenseCloseButton"));
        tryCompare(licenseDialog, "visible", false);

        var terminal = dialog.components.find(function(component) { return component.id === "swift-terminal"; });
        verify(terminal !== undefined, "The catalog must include the vendored terminal component.");
        control("dependencyFilter").text = terminal.name;
        tryCompare(list, "count", 1);
        tryVerify(function() { return findVisualChild(list, "dependencyLicense-swift-terminal") !== null; });
        mouseClick(control("dependencyLicense-swift-terminal"));
        tryCompare(licenseDialog, "visible", true);
        compare(licenseDialog.component.id, "swift-terminal");
        compare(licenseDialog.component.license, "Unavailable; verification required");
        verify(licenseText.text.indexOf("Verification required: no LICENSE") >= 0);
        verify(licenseText.text.indexOf("Permission is hereby granted") < 0,
               "A missing upstream license must not display the project's MIT grant.");
        keyClick(Qt.Key_Escape);
        tryCompare(licenseDialog, "visible", false);
        keyClick(Qt.Key_Escape);
        tryCompare(dialog, "visible", false);
        compare(mockBackend.calls.length, 0);
        compare(mockBackend.errorMessage, "D-Bus request failed.");
    }
    function test_dependencyDialogsFitCompactViewport_data() {
        return [{tag: "light", darkMode: false}, {tag: "dark", darkMode: true}];
    }
    function test_dependencyDialogsFitCompactViewport(data) {
        desktop.showNormal();
        tryCompare(desktop, "visibility", Window.Windowed);
        verifyRendered(desktop.contentItem);
        desktop.width = 640;
        desktop.height = 360;
        desktop.darkMode = data.darkMode;
        tryCompare(desktop, "width", 640);
        tryCompare(desktop, "height", 360);
        var dialog = openDependenciesDialog();
        verifyDialogFitsWindow(dialog);
        var list = control("dependenciesList");
        verify(list.width > 0 && list.height > 0);
        var filter = control("dependencyFilter");
        filter.text = "__no_matching_dependency__";
        tryCompare(list, "count", 0);
        var bridge = dialog.components.find(function(component) { return component.id === "qtbridge"; });
        verify(bridge !== undefined);
        filter.text = bridge.name;
        tryCompare(list, "count", 1);
        filter.forceActiveFocus();
        keyClick(Qt.Key_Down);
        tryCompare(list, "activeFocus", true);
        keyClick(Qt.Key_Return);
        var licenseDialog = control("dependencyLicenseDialog");
        tryCompare(licenseDialog, "visible", true);
        verifyDialogFitsWindow(licenseDialog);
        var licenseText = control("dependencyLicenseText");
        tryCompare(licenseText, "activeFocus", true);
        var scroll = control("dependencyLicenseScroll");
        verify(licenseText.contentWidth <= scroll.availableWidth + 1);
        keyClick(Qt.Key_End, Qt.ControlModifier);
        tryVerify(function() { return scroll.contentItem.contentY > 0; }, 5000,
                  "The embedded license must remain scrollable in a compact window.");
        var close = control("dependencyLicenseCloseButton");
        var closePosition = close.mapToItem(desktop.contentItem, 0, 0);
        verify(closePosition.x >= 0 && closePosition.x + close.width <= desktop.width);
        verify(closePosition.y >= 0 && closePosition.y + close.height <= desktop.height);
        mouseClick(close);
        tryCompare(licenseDialog, "visible", false);
        mouseClick(control("dependenciesCloseButton"));
        tryCompare(dialog, "visible", false);
        compare(mockBackend.calls.length, 0);
    }
    function test_profileSelectionRequiresApply() {
        var selector = control("profileSelector");
        selector.currentIndex = 1;
        selector.activated(1);
        compare(desktop.selectedProfileId, "music");
        compare(mockBackend.calls.length, 0);
        control("applyProfileButton").clicked();
        compare(mockBackend.calls.length, 1);
        compare(mockBackend.calls[0].method, "ActivateProfile");
        compare(mockBackend.calls[0].first, "music");
    }
    function test_playbackFrameSelectionTracksServiceAndRollsBack() {
        var picker = control("playbackFrames");
        verify(picker.enabled);
        compare(picker.count, 5);
        compare(picker.currentIndex, 1);
        verify(picker.currentText.indexOf("64") >= 0);
        verify(picker.currentText.indexOf("1.33") >= 0);
        compare(mockBackend.calls.length, 0);
        picker.currentIndex = 2;
        picker.activated(2);
        compare(mockBackend.calls[0].method, "SetProfileOptions");
        compare(mockBackend.calls[0].first, "balanced");
        compare(JSON.parse(mockBackend.calls[0].second), {playback_frames: 128});
        verify(!picker.enabled);
        mockBackend.errorMessage = "Could not verify Game playback.";
        mockBackend.busy = false;
        tryCompare(picker, "currentIndex", 1);
        var state = fixture();
        state.profiles[1].options.playback_frames = 512;
        mockBackend.stateJSON = JSON.stringify(state);
        desktop.selectedProfileId = "music";
        tryCompare(picker, "currentIndex", 4);
        picker.currentIndex = 3;
        picker.activated(3);
        compare(mockBackend.calls[1].first, "music");
        compare(JSON.parse(mockBackend.calls[1].second).playback_frames, 256);
        state.profiles[1].options.playback_frames = 256;
        mockBackend.stateJSON = JSON.stringify(state);
        mockBackend.busy = false;
        tryCompare(picker, "currentIndex", 3);
        compare(mockBackend.calls.length, 2);
    }
    function test_playbackFramesHiddenForVoiceAndOlderService() {
        var picker = control("playbackFrames");
        var state = fixture();
        state.profiles[0].template = "voice";
        mockBackend.stateJSON = JSON.stringify(state);
        tryCompare(picker, "visible", false);
        desktop.selectedProfileId = "music";
        tryCompare(picker, "visible", true);
        delete state.playback_frame_choices;
        mockBackend.stateJSON = JSON.stringify(state);
        tryCompare(picker, "visible", false);
        compare(mockBackend.calls.length, 0);
    }
    function test_failedEqualizerApplyPreservesDraft() {
        var page = control("soundPage");
        page.changeBand(0, 7);
        control("equalizerApplyButton").clicked();
        compare(mockBackend.calls[0].method, "SetProfileOptions");
        compare(JSON.parse(mockBackend.calls[0].second).eq[0], 7);
        verify(page.equalizerDirty);
        mockBackend.errorMessage = "The audio graph rejected this change.";
        mockBackend.busy = false;
        mockBackend.stateJSON = JSON.stringify(fixture());
        wait(30);
        verify(page.equalizerDirty);
        compare(page.equalizerDraft[0], 7);
        verify(!page.equalizerSubmitting);
    }
    function test_successfulEqualizerApplyUsesAcknowledgedState() {
        var page = control("soundPage");
        page.changeBand(2, -4);
        control("equalizerApplyButton").clicked();
        var state = fixture();
        state.profiles[0].options.eq[2] = -4;
        state.profiles[0].options.eq_enable = true;
        mockBackend.stateJSON = JSON.stringify(state);
        mockBackend.busy = false;
        wait(30);
        verify(!page.equalizerDirty);
        compare(page.equalizerDraft[2], -4);
    }
    function test_backgroundRefreshPreservesDraft() {
        var page = control("soundPage");
        page.changeBand(9, 3);
        mockBackend.refreshing = true;
        var state = fixture();
        state.host_levels.mic_volume = 30;
        mockBackend.stateJSON = JSON.stringify(state);
        mockBackend.refreshing = false;
        wait(30);
        verify(page.equalizerDirty);
        compare(page.equalizerDraft[9], 3);
        verify(control("equalizerApplyButton").enabled);
        compare(mockBackend.calls.length, 0);
        control("equalizerDiscardButton").clicked();
        verify(!page.equalizerDirty);
        compare(page.equalizerDraft[9], 0);
    }
    function test_busyDisablesMutations() {
        mockBackend.busy = true;
        verify(!control("applyProfileButton").enabled);
        verify(!control("profileSelector").enabled);
        desktop.invoke("ActivateProfile", "music", "", 0);
        compare(mockBackend.calls.length, 0);
    }
    function test_unknownDisconnectedState() {
        mockBackend.connected = false;
        mockBackend.stateJSON = "{}";
        wait(30);
        compare(desktop.selectedProfile, null);
        verify(!control("equalizerPanel").visible);
        verify(!control("applyProfileButton").enabled);
        desktop.invoke("SetHostField", "mic_volume", "", 50);
        compare(mockBackend.calls.length, 0);
    }
    function test_keyboardFocusScrollsIntoView() {
        desktop.height = 680;
        var volume = control("hostVolume_game_volume");
        var scroll = control("contentScroll");
        volume.forceActiveFocus(Qt.TabFocusReason);
        wait(50);
        var position = volume.mapToItem(scroll.contentItem, 0, 0);
        verify(position.y >= 0 && position.y + volume.height <= scroll.height,
               "Keyboard-focused volume control must remain inside the viewport.");
        compare(mockBackend.calls.length, 0);
    }
    function test_deleteDialogHasKeyboardFocus() {
        desktop.confirmDeleteProfile();
        wait(30);
        tryCompare(control("deleteProfileDialog"), "activeFocus", true);
        keyClick(Qt.Key_Escape);
        tryVerify(function() { return !control("deleteProfileDialog").visible; });
        compare(mockBackend.calls.length, 0);
    }
    function test_compactViewportKeepsFieldsAccessible() {
        desktop.showNormal();
        tryCompare(desktop, "visibility", Window.Windowed);
        verifyRendered(desktop.contentItem);
        desktop.width = 640;
        desktop.height = 360;
        tryCompare(desktop, "width", 640);
        tryCompare(desktop, "height", 360);
        desktop.currentPage = 3;
        wait(50);
        verify(desktop.compactNavigation);
        var scroll = control("contentScroll");
        var fields = ["applicationNameInput", "applicationProfileSelector", "applicationPriorityInput"];
        for (var index = 0; index < fields.length; index++) {
            var field = control(fields[index]);
            field.forceActiveFocus(Qt.TabFocusReason);
            wait(30);
            var position = field.mapToItem(scroll.contentItem, 0, 0);
            verify(position.x >= 0 && position.x + field.width <= scroll.width,
                   fields[index] + " must fit the logical viewport width.");
            verify(position.y >= 0 && position.y + field.height <= scroll.height,
                   fields[index] + " must remain visible when focused.");
        }
        desktop.currentPage = 0;
        control("soundPage").changeBand(0, 1);
        var apply = control("equalizerApplyButton");
        apply.forceActiveFocus(Qt.TabFocusReason);
        tryVerify(function() {
            var position = apply.mapToItem(scroll.contentItem, 0, 0);
            return position.x + apply.width <= scroll.width
                && position.y >= 0 && position.y + apply.height <= scroll.height;
        }, 5000, "Equalizer actions must fit the logical viewport after navigation and focus settle.");
        compare(mockBackend.calls.length, 0);
    }
    function test_unicodeProfileNameRemainsLiteral() {
        desktop.openProfileDialog(false);
        control("profileNameField").text = "마이크 프로필 日本語";
        control("profileDialog").accept();
        compare(mockBackend.calls[0].first, "마이크 프로필 日本語");
    }
    function test_profileDialogFitsCompactResize() {
        desktop.openProfileDialog(false);
        desktop.showNormal();
        tryCompare(desktop, "visibility", Window.Windowed);
        verifyRendered(desktop.contentItem);
        desktop.width = 640;
        desktop.height = 360;
        tryCompare(desktop, "width", 640);
        tryCompare(desktop, "height", 360);
        wait(50);
        var dialog = control("profileDialog");
        verify(dialog.x >= 0 && dialog.y >= 0);
        verify(dialog.x + dialog.width <= desktop.width);
        verify(dialog.y + dialog.height <= desktop.height);
        compare(mockBackend.calls.length, 0);
    }
    function test_ambientControlsRequireAmbientMode() {
        desktop.currentPage = 2;
        wait(30);
        var noiseControl = control("noiseControlFields").itemAt(0);
        verify(!findChild(noiseControl, "deviceToggle").visible);
        verify(findChild(noiseControl, "deviceChoice").visible);
        verify(!findChild(noiseControl, "deviceSlider").visible);
        var ambient = control("noiseControlFields").itemAt(1);
        verify(!findChild(ambient, "deviceToggle").visible);
        verify(!findChild(ambient, "deviceChoice").visible);
        verify(findChild(ambient, "deviceSlider").visible);
        var focus = control("noiseControlFields").itemAt(2);
        verify(findChild(focus, "deviceToggle").visible);
        verify(!findChild(focus, "deviceChoice").visible);
        verify(!findChild(focus, "deviceSlider").visible);
        verify(!control("noiseControlFields").itemAt(1).enabled);
        var state = fixture();
        state.device.fields.anc = 2;
        mockBackend.stateJSON = JSON.stringify(state);
        wait(30);
        verify(control("noiseControlFields").itemAt(1).enabled);
        compare(mockBackend.calls.length, 0);
    }
    function test_profileCreationRequiresConfirmation() {
        desktop.openProfileDialog(false);
        var dialog = control("profileDialog");
        var name = control("profileNameField");
        verify(dialog.visible);
        tryCompare(name, "activeFocus", true);
        verify(!dialog.standardButton(Dialog.Save).enabled);
        compare(mockBackend.calls.length, 0);
        name.text = "Studio";
        verify(dialog.standardButton(Dialog.Save).enabled);
        dialog.accept();
        compare(mockBackend.calls.length, 1);
        compare(mockBackend.calls[0].method, "CreateProfile");
        compare(mockBackend.calls[0].first, "Studio");
        compare(mockBackend.calls[0].second, "balanced");
    }
    function test_failedMicrophoneGainRestoresReportedState() {
        desktop.currentPage = 1;
        wait(50);
        var gain = control("microphoneGainSwitch");
        verify(!gain.checked);
        revealControl(gain);
        mouseClick(gain);
        compare(mockBackend.calls.length, 1);
        verify(gain.checked);
        mockBackend.errorMessage = "Microphone gain could not be applied.";
        mockBackend.busy = false;
        wait(30);
        verify(!gain.checked);
    }
    function test_failedNoiseControlRestoresReportedState() {
        desktop.currentPage = 2;
        wait(30);
        var field = control("noiseControlFields").itemAt(0);
        var choice = findChild(field, "deviceChoice");
        choice.currentIndex = 2;
        choice.activated(2);
        compare(mockBackend.calls[0].method, "SetDeviceField");
        compare(mockBackend.calls[0].value, 2);
        mockBackend.errorMessage = "Headset did not acknowledge noise control.";
        mockBackend.busy = false;
        compare(choice.currentIndex, 0);
    }
    function test_failedMicrophoneVolumeRestoresReportedState() {
        desktop.currentPage = 1;
        wait(50);
        var volume = control("hostVolume_mic_volume");
        compare(volume.value, 70);
        revealControl(volume);
        mouseClick(volume, volume.width * 0.4, volume.height / 2);
        tryCompare(mockBackend, "busy", true);
        compare(mockBackend.calls[0].method, "SetHostField");
        compare(mockBackend.calls[0].first, "mic_volume");
        verify(volume.value !== 70);
        mockBackend.errorMessage = "Microphone volume could not be applied.";
        mockBackend.busy = false;
        compare(volume.value, 70);
    }
    function test_profileDialogKeyboardCancel() {
        desktop.openProfileDialog(false);
        var dialog = control("profileDialog");
        tryCompare(control("profileNameField"), "activeFocus", true);
        keyClick(Qt.Key_Escape);
        tryVerify(function() { return !dialog.visible; });
        compare(mockBackend.calls.length, 0);
    }
    function test_renameAndDeleteUseProfileIdentifier() {
        var state = fixture();
        state.profiles.push({id: "custom-studio", name: "Studio", built_in: false, options: state.profiles[0].options});
        mockBackend.stateJSON = JSON.stringify(state);
        desktop.selectedProfileId = "custom-studio";
        desktop.openProfileDialog(true);
        compare(control("profileNameField").text, "Studio");
        control("profileNameField").text = "Recording";
        control("profileDialog").accept();
        compare(mockBackend.calls[0].method, "RenameProfile");
        compare(mockBackend.calls[0].first, "custom-studio");
        compare(mockBackend.calls[0].second, "Recording");
        mockBackend.busy = false;
        desktop.confirmDeleteProfile();
        var dialog = control("deleteProfileDialog");
        verify(dialog.visible);
        compare(mockBackend.calls.length, 1);
        dialog.accept();
        compare(mockBackend.calls[1].method, "DeleteProfile");
        compare(mockBackend.calls[1].first, "custom-studio");
    }
    function test_packagedInstallationOffersNoBundleInstall() {
        openSettings();
        verify(!control("installSection").visible);
        verify(!control("installDialog").opened);
    }
    function test_portableBundleOffersInstallationAndRelaunch() {
        mockBackend.bundleStage = "available";
        let dialog = control("installDialog");
        tryCompare(dialog, "opened", true);
        compare(dialog.title, "Install INZONE on this computer");
        let install = control("startInstallButton");
        compare(install.text, "Install");
        mouseClick(install);
        compare(mockBackend.installRequests, 1);
        tryCompare(control("dismissInstallButton"), "enabled", false);
        tryCompare(install, "enabled", false);
        mockBackend.bundleDetail = "INZONE is installed for your user and now opens from the applications menu.";
        mockBackend.bundleStage = "done";
        let open = control("openInstalledButton");
        tryCompare(open, "visible", true);
        verify(!install.visible);
        compare(dialog.title, "INZONE is installed");
        mouseClick(open);
        compare(mockBackend.launchRequests, 1);
        // The mock refuses the launch, so this window stays open.
        verify(desktop.visible);
    }
    function test_managedAppImageInstallsServiceAndContinuesToSetup() {
        mockBackend.bundleManaged = true;
        mockBackend.bundleStage = "available";
        let dialog = control("installDialog");
        tryCompare(dialog, "opened", true);
        mouseClick(control("startInstallButton"));
        compare(mockBackend.installRequests, 1);
        mockBackend.bundleStage = "done";
        let setup = control("setupAfterInstallButton");
        tryCompare(setup, "visible", true);
        verify(!control("openInstalledButton").visible);
        verify(!control("dismissInstallButton").visible);
        mouseClick(setup);
        tryCompare(dialog, "opened", false);
        tryCompare(control("setupDialog"), "opened", true);
        compare(mockBackend.launchRequests, 0);
    }
    function test_newReleaseShowsNotesAndCanBeSkipped() {
        mockBackend.updateVersion = "0.2.0";
        mockBackend.updateNotes = "## Changes\n- Faster setup";
        mockBackend.updateURL = "https://github.com/owner/inzone-linux/releases/tag/v0.2.0";
        mockBackend.updatePublished = "2026-12-21T10:00:00Z";
        mockBackend.updateStage = "available";
        let dialog = control("updateDialog");
        tryCompare(dialog, "opened", true);
        compare(dialog.title, "INZONE 0.2.0 is available");
        verify(control("updateNotes").text.indexOf("Faster setup") >= 0);
        verify(control("updateSummary").text.indexOf("2026-12-21") >= 0);
        compare(control("downloadUpdateButton").text, "Download");
        mouseClick(control("skipUpdateButton"));
        tryCompare(dialog, "opened", false);
        compare(mockBackend.skippedVersions, ["0.2.0"]);
        openSettings();
        tryCompare(control("updatesSection"), "visible", true);
        verify(control("showUpdateButton").visible);
        mouseClick(control("showUpdateButton"));
        tryCompare(dialog, "opened", true);
        mouseClick(control("laterUpdateButton"));
        tryCompare(dialog, "opened", false);
    }
    function test_updateWaitsForOpenDialogsAndSettingsControlChecks() {
        mockBackend.bundleStage = "available";
        tryCompare(control("installDialog"), "opened", true);
        mockBackend.updateKind = "managed";
        mockBackend.updateVersion = "0.2.0";
        mockBackend.updateStage = "available";
        verify(!control("updateDialog").opened);
        mouseClick(control("dismissInstallButton"));
        tryCompare(control("updateDialog"), "opened", true);
        compare(control("downloadUpdateButton").text, "View release");
        mouseClick(control("laterUpdateButton"));
        tryCompare(control("updateDialog"), "opened", false);
        openSettings();
        // Keyboard activation reaches controls that a scaled window scrolls out of view.
        control("checkUpdatesButton").forceActiveFocus();
        keyClick(Qt.Key_Space);
        compare(mockBackend.updateChecks, 1);
        verify(!control("checkUpdatesButton").enabled);
        control("automaticUpdatesAction").forceActiveFocus();
        keyClick(Qt.Key_Space);
        compare(mockBackend.automaticChanges, [false]);
    }
    function test_buildsWithoutReleaseRepositoryHideUpdates() {
        openSettings();
        verify(!control("updatesSection").visible);
    }
    function test_bundleInstallErrorOffersRetryAndSettingsEntry() {
        mockBackend.bundleStage = "update";
        let dialog = control("installDialog");
        tryCompare(dialog, "opened", true);
        compare(control("startInstallButton").text, "Update");
        mockBackend.bundleDetail = "Cannot switch the current bundle.";
        mockBackend.bundleStage = "error";
        tryCompare(control("installStatus"), "text", "Cannot switch the current bundle.");
        compare(control("startInstallButton").text, "Retry");
        mouseClick(control("dismissInstallButton"));
        tryCompare(dialog, "opened", false);
        openSettings();
        tryCompare(control("installSection"), "visible", true);
        mouseClick(control("installButton"));
        tryCompare(dialog, "opened", true);
    }
}
