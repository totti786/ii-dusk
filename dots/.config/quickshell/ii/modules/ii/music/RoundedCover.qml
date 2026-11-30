import QtQuick

import qs.modules.ii.audioPlayer.components
import "MusicFormat.js" as Fmt

/** A cover from a saved file or a web address, or a coloured shape while there is none. */
AudioArt {
    id: root

    property string path: ""

    source: Fmt.fileUrl(root.path)
    seed: root.path
}
