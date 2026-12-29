// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// The page beside this in a window that nobody sees, in an Electron that has only this for a program. See tools/programs.sh.
const { app, BrowserWindow } = require('electron');
const path = require('path');

// All in one process, in which the plug-in's device is, and nothing kept from one run to the next
for (const name of ['use-mock-keychain', 'in-process-gpu', 'no-sandbox', 'disable-gpu-sandbox', 'disable-gpu-shader-disk-cache']) {
    app.commandLine.appendSwitch(name);
}
app.setPath('userData', process.env.PROGRAMS_DATA);
setTimeout(() => { console.log('wrong the page has no end'); app.exit(3); }, 90000);

app.whenReady().then(async () => {
    if (app.dock) {
        app.dock.hide();
    }
    const window = new BrowserWindow({ show: false, width: 300, height: 300, webPreferences: { offscreen: true } });
    window.webContents.on('console-message', (event, level, message) => console.log(message || event.message));
    await window.loadFile(path.join(__dirname, 'page.html'));
    let wrong = await window.webContents.executeJavaScript(`go(${process.env.V3DREAL === undefined})`).catch(error => { console.log('wrong the page: ' + error); return 1; });
    const status = app.getGPUFeatureStatus();
    for (const name of ['gpu_compositing', 'rasterization', '2d_canvas', 'webgl', 'webgpu']) {
        if (!String(status[name]).startsWith('enabled')) {
            console.log('wrong ' + name + ' is ' + status[name]);
            wrong++;
        }
    }
    console.log(wrong === 0 ? 'through' : 'not through');
    app.exit(wrong === 0 ? 0 : 1);
});
