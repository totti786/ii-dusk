import QtQuick

/**
 * The ids of some jobs, edited in place. Every poll hands over a fresh array, and a Repeater
 * fed with it would rebuild every row, restarting each progress bar from nothing.
 */
ListModel {
    id: root

    function sync(jobs: var): void {
        const want = jobs.map(j => String(j.id));
        for (let i = root.count - 1; i >= 0; i--)
            if (!want.includes(root.get(i).jobId))
                root.remove(i);
        for (let i = 0; i < want.length; i++) {
            if (i < root.count && root.get(i).jobId === want[i])
                continue;
            let at = -1;
            for (let k = i + 1; k < root.count; k++)
                if (root.get(k).jobId === want[i]) { at = k; break; }
            if (at >= 0)
                root.move(at, i, 1);
            else
                root.insert(i, { jobId: want[i] });
        }
    }
}
