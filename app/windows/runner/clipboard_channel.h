#ifndef RUNNER_CLIPBOARD_CHANNEL_H_
#define RUNNER_CLIPBOARD_CHANNEL_H_

#include <flutter/binary_messenger.h>

// Registers the "lanlink/clipboard" method channel.
//
// Reads copied file paths (CF_HDROP) or bitmap screenshots (CF_BITMAP, encoded
// as PNG to a temp directory via WIC) from the Windows clipboard so Ctrl+V in
// a conversation can stage files/screenshots directly without third-party
// plugins.
void RegisterClipboardChannel(flutter::BinaryMessenger* messenger);

#endif  // RUNNER_CLIPBOARD_CHANNEL_H_
