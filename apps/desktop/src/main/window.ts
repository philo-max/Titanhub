import { BrowserWindow, shell } from 'electron';
import path from 'path';

export function createMainWindow(loadUrl: string, backendUrl?: string): BrowserWindow {
  const win = new BrowserWindow({
    width: 1280,
    height: 820,
    minWidth: 960,
    minHeight: 600,
    title: 'Titanhub',
    backgroundColor: '#08090a',
    show: false,
    webPreferences: {
      preload: path.join(__dirname, '../preload/index.js'),
      nodeIntegration: false,
      contextIsolation: true,
      sandbox: true,
      webSecurity: true,
      autoplayPolicy: 'no-user-gesture-required',
      additionalArguments: backendUrl ? [`--api-base=${backendUrl}`] : [],
    },
  });

  // Open external links in default browser rather than inside app
  win.webContents.setWindowOpenHandler(({ url }) => {
    if (url.startsWith('https:') || url.startsWith('http:')) {
      void shell.openExternal(url);
    }
    return { action: 'deny' };
  });

  win.once('ready-to-show', () => {
    win.show();
  });

  // The frontend learns the backend URL exclusively from the preload bridge
  // (window.titanhubDesktop.apiBase, fed by the --api-base additionalArgument
  // above). We deliberately do NOT append an ?apiBase= query parameter: since
  // v1.1.8 the web client ignores URL-supplied API bases, because a crafted
  // link could otherwise redirect credentials to an attacker server.
  void win.loadURL(loadUrl);

  return win;
}
