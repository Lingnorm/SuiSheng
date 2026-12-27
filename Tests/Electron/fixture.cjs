const {app, BrowserWindow} = require('electron')
const path = require('node:path')
const fs = require('node:fs')
const {createInterface} = require('node:readline')

// This file and all browser state live in the test's temporary directory.
app.setPath('userData', fs.mkdtempSync(path.join(__dirname, 'profile-')))
app.commandLine.appendSwitch('disable-background-networking')
const ready = app.whenReady().then(async () => {
    const win = new BrowserWindow({
        width: 480, height: 270, title: '随声 · 输入测试', show: false,
        webPreferences: {contextIsolation: true, nodeIntegration: false, sandbox: true}
    })
    await win.loadFile(path.join(__dirname, 'fixture.html'))
    win.show()
    app.focus({steal: true})
    win.focus()
    win.webContents.focus()
    return win
})

const lines = createInterface({input: process.stdin})
lines.on('line', async name => {
    try {
        const win = await ready
        const result = await win.webContents.executeJavaScript('sample(' + JSON.stringify(name) + ')')
        process.stdout.write(result + '\n')
    } catch (error) {
        console.error(error)
        process.stdout.write('error\n')
    }
})
lines.on('close', () => app.quit())
app.on('window-all-closed', () => app.quit())
