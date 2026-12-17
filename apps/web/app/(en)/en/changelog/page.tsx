import type { Metadata } from 'next';
import { alternates } from '@/lib/i18n';
import { ArticlePage } from '@/components/ArticlePage';
export const metadata: Metadata = { title: 'Release Notes', alternates: alternates('en', '/changelog/') };
export default function Page() { return <ArticlePage locale="en" title="Every step, on the record." lead="Versions not marked as released have no public installer.">
<h2>0.9.27 · December 17, 2026</h2><ul>
<li>Improved macOS 26 extension recovery compatibility: an idle, empty Xcode / CoreDevice virtual mount (DeviceFS) no longer blocks manual recovery. When another file system extension or unverified state blocks recovery, Volisle now clearly advises saving your work and restarting your Mac, and includes the redacted file system category in diagnostics.</li>
<li>Kept public GitHub feedback available alongside in-app feedback in Settings → Support, the Help menu, and the feedback window, with a one-click fallback to GitHub if in-app submission fails.</li>
</ul>
<h2>0.9.26 · December 16, 2026</h2><ul>
<li>On macOS 26, if the extension fails to start after an update, Volisle can now offer manual recovery after verifying the connection failure, even if the previous extension process has exited. Safely eject external drives and disk images first, then check the NTFS engine in Settings.</li>
<li>After a read/write mount times out, Volisle pauses automatic attempts and checks whether the system still holds the device. If the device is busy, do not force eject or unplug it.</li>
</ul>
<h2>0.9.25 · December 16, 2026</h2><ul>
<li>On macOS 26, Volisle checks the NTFS extension before switching to read/write mode. If it detects a launch failure or timeout, it leaves the original mount in place.</li>
<li>Check the extension from NTFS Engine in Settings, even without a drive connected. The check does not change permissions or stop system services.</li>
<li>After a confirmed extension connection failure, safely eject all external drives and disk images to try manual recovery. Resetting interrupts file system extension requests for this account and requires confirmation. Volisle then mounts a built-in read-only test image and checks that it can read a file. You still need to verify read/write access on your own drive.</li>
<li>Diagnostics now distinguish past extension launch failures from disk issues.</li>
</ul>
<h2>0.9.24 · December 15, 2026</h2><ul>
<li>Preview the diagnostic summary and write your feedback while logs load. Choose “Summary Only” to send feedback right away without runtime logs.</li>
<li>Select an external disk and open More → Disk Health to review I/O errors from the past 24 hours. Each partition has its own backup or troubleshooting advice.</li>
<li>On supported drives and connections, you can manually check S.M.A.R.T. status without writing to the disk. A drive can still have hardware problems even if it reports no warnings.</li>
<li>If an NTFS read/write mount times out, the diagnostic report uses available logs to show how long it took, the last recorded FSKit stage and the recovery outcome.</li>
</ul>
<h2>0.9.23 · December 15, 2026</h2><ul>
<li>Send feedback directly from “Can’t write? Check why”. Choose what happened and when it started. If you include diagnostics, you can also select the affected partition.</li>
<li>Attach one screenshot and preview or remove it before sending. Hide personal information and keys first. Screenshots are not automatically redacted.</li>
<li>Diagnostics shows write access for each NTFS partition and records where an attempt failed and whether Volisle restored read-only access.</li>
<li>If a recent attempt to enable writing timed out and the partition is back in read-only mode, Volisle skips the automatic retry for this connection when you reopen the app. You can still enable writing manually.</li>
</ul>
<h2>0.9.22 · December 15, 2026</h2><ul>
<li>Send feedback from Settings → Support or the diagnostics preview without a GitHub account. Copy the feedback ID after submission.</li>
<li>Review the complete redacted report before sending or opt out. Feedback is private to the developer and retained for 90 days.</li>
<li>Improved redaction of paths with spaces and authorization fields.</li>
</ul>
<h2>0.9.21 · December 15, 2026</h2><ul>
<li>Preview and optionally include redacted diagnostics in the feedback form. Long logs prioritize key errors. You decide when to submit.</li>
<li>Diagnostics distinguishes extension availability from the last read-write mount result. Mount stages are logged, and verbose errors are less likely to cause timeouts.</li>
<li>After a check or repair, Volisle stops if completion is uncertain or remounting fails. It verifies the partition again before resuming write access.</li>
<li>Adjusted the Settings title bar and aligned the main window divider.</li>
</ul>
<h2>0.9.20 · December 15, 2026</h2><ul>
<li>Turn off “Show disks with other formats” to show only NTFS and recognized BitLocker disks in the sidebar and menu bar. Finder is unaffected.</li>
<li>Diagnostics now shows disk and component status while the last 24 hours of logs load in the background. Closing the preview cancels the read.</li>
<li>Search the activity log or show errors only, with the newest entries first. Copying and exporting as text or JSON always include the full report.</li>
</ul>
<h2>0.9.19 · December 14, 2026</h2><ul>
<li>Settings now groups related controls and descriptions. General shows how to find disks with other formats when they are hidden.</li>
<li>Switch between light and dark modes in Appearance. Use the slider or the minus and plus buttons to adjust text in one-point steps. Click the size to choose a preset.</li>
<li>Permissions &amp; Extensions shows the NTFS engine status at a glance. Updates shows your installed version and reflects whether automatic checks are on.</li>
<li>Find help, feedback and diagnostic reports in Support. Your existing font and disk preferences are preserved.</li>
</ul>
<h2>0.9.18 · December 14, 2026</h2><ul>
<li>Choose a font and weight in Settings → Appearance. Adjust text from 12 to 20 pt in one-point steps. The default is PingFang SC Medium at 16 pt. Press ⌘0 to reset the size.</li>
<li>The sidebar and menu bar can show external exFAT, FAT32 and APFS volumes. New installations show them by default. After upgrading, expand Other Disks or turn them on in Settings → General.</li>
<li>Copying many small files now requires fewer interface updates. Volisle estimates time remaining when a transfer rate is available and refreshes free space after copying.</li>
<li>Fixed an issue that could prevent your Mac from sleeping when the keep-awake option was off.</li>
<li>Settings are organized into seven categories with fewer repeated background checks. Disk operations show their current step, and you can view and copy error details.</li>
</ul>
<h2>0.9.17 · December 14, 2026</h2><ul>
<li>If macOS cannot load or contact Volisle NTFS, you can now go straight to extension settings.</li>
<li>Volisle now detects stalled NTFS write mounts sooner and verifies the drive state afterward.</li>
<li>When a Mac check finds an unreadable NTFS file record, a backup reminder stays visible on that partition even after a later mount error.</li>
</ul>
<h2>0.9.16 · December 14, 2026</h2><ul>
<li>Volisle checks each BitLocker partition separately. Eligible volumes with a verified clear protector alone can be opened read-only on request. Recovery-only volumes prompt for a recovery key.</li>
<li>If encryption or decryption is incomplete, Volisle asks you to check the volume in Windows before proceeding.</li>
<li>Improved error messages and diagnostics distinguish preflight failures from mount failures.</li>
</ul>
<h2>0.9.14 · December 5, 2026</h2><ul>
<li>Improved: Launching Volisle directly from the installer disk image (DMG), Downloads, Desktop, or macOS App Translocation now prompts right at launch with a one-click option to move Volisle into Applications and reopen automatically, preventing setup from stalling at step 2 (enabling the file system extension).</li>
<li>Improved: When Volisle is already present in Applications, the launch prompt detects whether it is the same version, a different version, or already running—offering to open, safely replace, or switch to it—and falls back to revealing Applications in Finder if write permission is unavailable.</li>
</ul>
<h2>0.9.13 · November 30, 2026</h2><ul>
<li>Improved: Better identification of third-party NTFS tools (including iBoysoft NTFS, Tuxera NTFS, Paragon NTFS, macFUSE, TT NTFS, and xNTFS), distinguishing whether a detected volume is mounted or unmounted.</li>
<li>Fixed: Legacy third-party drivers (such as /Library/Filesystems/ bundles, Tuxera, and macFUSE) do not appear in macOS File System Extensions. Volisle now gives driver-specific disable or cleanup steps instead of always sending you to File System Extensions Settings.</li>
</ul>
<h2>0.9.12 · November 17, 2026</h2><ul>
<li>Fixed an issue where some mounted NTFS volumes were hidden on the Finder desktop. Hidden files and folders on the volume continue to be hidden.</li>
</ul>
<h2>0.9.11 · November 10, 2026</h2><ul>
<li>Export selected photos and videos from the disk detail page as unmodified originals. Live Photos retain both their image and paired video.</li>
<li>Download iCloud originals on demand, with preparation progress and cancellation, then use the existing copy queue with write confirmation and reconnect recovery.</li>
<li>Add compatibility with Windows 7 BitLocker AES-128 and AES-256 Elephant Diffuser encryption, validated with physical encrypted partitions and bidirectional Windows/Mac file checks.</li>
<li>Fix disk paths becoming unavailable to some applications after enabling NTFS write access by restoring normal volume-name paths.</li>
<li>See the website for compatibility limits. Try a small set of backed-up data with your own disk and library first.</li>
</ul>
<h2>0.9.10 · October 27, 2026</h2><ul>
<li>Run up to two copy tasks on the same disk. Conflicting files and folders wait their turn; pause, resume and cancel each task independently.</li>
<li>Show separate comparison and transfer speeds after resuming, with a clear summary of existing data reused.</li>
<li>Improve source and destination selection by reducing two-step window transition delays and remembering the source folder separately.</li>
<li>Strengthen task protection during cancellation, disconnection and reconnection so one task cannot remove another task&#x27;s partial files.</li>
</ul>
<h2>0.9.9 · October 26, 2026</h2><ul>
<li>New: Live transfer speed for in-app copies. Choose Copy to This Disk or drag files into the Volisle window to see it.</li>
<li>Speed reflects data transferred over roughly the last three seconds. It hides during pause and comparison, restarts after resuming, and excludes skipped or reused files.</li>
</ul>
<h2>0.9.8 · October 22, 2026</h2><ul>
<li>Add independent menu bar and Dock icon visibility settings that remember your choice.</li>
<li>Keep running in the background with icons hidden, and reopen Volisle from Applications or Spotlight.</li>
</ul>
<h2>0.9.7 · October 22, 2026</h2><ul>
<li>Fix misleading NTFS log safety messages and clarify read-only checks and diagnostics.</li>
</ul>
<h2>0.9.6 · October 21, 2026</h2><ul>
<li>Fix background component restoration being skipped during a concurrent status check after an update.</li>
<li>Replace indefinite setup spinners with guidance when waiting times out or the connection fails.</li>
<li>Keep software updates available when the background component is temporarily disconnected.</li>
</ul>
<h2>0.9.5 · October 19, 2026</h2><ul>
<li>Fixed: recovery checks could fail on some large NTFS disks when a single read exceeded the supported transfer size.</li>
<li>Improved: recovery checks perform fewer small reads while preserving full file-record and allocation verification.</li>
<li>Improved: the recovery window shows its current stage and elapsed time, explains potentially long waits and cancellation limits, and keeps waiting while the background operation is still running.</li>
<li>Fixed: a failed remount is reported separately after recovery; an unconfirmed background result stays pending verification instead of reporting success or allowing repeated operations.</li>
</ul>
<h2>0.9.4 · October 12, 2026</h2><ul>
<li>Fixed: unplugging a disk right after making it read-only, without ejecting it, could leave its last changes unwritten, and the disk would then refuse to open for writing. Volisle now keeps its recovery records a little longer and verifies them the next time you enable writing: unfinished changes are rolled back to the last intact state, and a note at the bottom asks you to check your most recent files. After making a disk read-only you are also reminded to eject before unplugging.</li>
<li>Fixed: a disk already stuck that way now gets a specific explanation, and “Check on Mac…” repairs it; once the check passes, writing works again.</li>
<li>Fixed: clicking “Make Read-Only” while a copy was still running used to show “Writing is temporarily unavailable” until the disk was replugged. The disk now stays writable, the copy continues, and you are asked to try again once the transfer is done.</li>
<li>Improved: files copied with “Copy to This Disk…” count as finished only once the drive has really written them (the disk stays connected for about 25 seconds, or is ejected from Volisle); if it was unplugged too early, they are verified again on the next connection.</li>
</ul>
<h2>0.9.3 · October 11, 2026</h2><ul>
<li>Security fix: “Check on Mac” could hang, or read memory that doesn’t belong to the disk, when a disk’s file records were damaged (or deliberately tampered with). Such records are now recognized and the check is refused, with nothing changed on the disk. Everyone is encouraged to update.</li>
<li>Improved: the built-in NTFS core is now NTFS-3G 2026.9.28, which checks damaged disk structures more thoroughly (permissions, attribute lists, the log, extended attributes, folder indexes) and copes better with bad disks.</li>
</ul>
<h2>0.9.2 · October 10, 2026</h2><ul>
<li>New: when &quot;Check on This Mac&quot; finds folder entries pointing to files or folders that were deleted, Volisle can remove those entries on your Mac, with your consent, and turn on writing. Everything it changes is backed up first and restored if any step fails. Checking the disk in Windows is still the safer option.</li>
<li>Improved: &quot;Check on This Mac&quot; is stricter and verifies that every folder entry still points to the original file; when it fails, it shows more specific technical details (without file names).</li>
<li>New: copies to different disks now run at the same time; copies to the same disk wait in line.</li>
</ul>
<h2>0.9.1 · October 9, 2026</h2><ul>
<li>Fixed: a disk that was not ejected safely from Windows and that Windows had also marked as needing a check could neither be recovered nor checked on the Mac, only on Windows. “Recover on Mac” now handles it: it finishes the changes Windows left unwritten, checks every file and folder, and only then allows writing; if anything is wrong, the disk is put back exactly as it was.</li>
<li>Improved: hidden files the Mac creates on its own (.DS_Store, files starting with ._, .Trashes and the like) no longer show up in Windows, even with “Hidden items” turned on. Dot files you create yourself are not affected. Such files created before can simply be deleted in Windows.</li>
<li>Improved: shorter button labels in the English interface, so none are cut off.</li>
</ul>
<h2>0.9.0 · October 9, 2026</h2><ul>
<li>New: up to two NTFS disks can be written at once. Each disk is on its own: unplugging one, making it read-only or ejecting it leaves the other untouched. A third disk stays read-only and gets write access once you eject one of them. Every disk being written has its own “Make Read-Only” on its page, and the menu bar offers it too.</li>
<li>New: choose the interface language in Settings (System, Simplified Chinese, Traditional Chinese or English), with a new Traditional Chinese interface.</li>
<li>Intel-based Macs as a beta: the installer now includes both the Apple silicon and the Intel version, and needs macOS 15.4 or later. The Intel version hasn’t been verified on an Intel Mac yet; if something goes wrong, export diagnostics in Settings → Support and send them in.</li>
<li>Fixed: when “Recover on This Mac” replayed the changes Windows hadn’t finished, it could read the disk’s basic layout wrongly and use the wrong cluster size; on an Intel Mac it failed outright.</li>
</ul>
<h2>0.8.4 · October 8, 2026</h2><ul>
<li>Faster “Open Files” after a copy: Volisle now confirms a copy by what the disk has actually written, usually in twenty-odd seconds instead of a fixed minute; slower drives get the time they need, and an unplug before that still rechecks and completes the copy when reconnected.</li>
<li>Fixed: while one disk was read-write, another disk connected meanwhile kept showing “processing” with every button greyed out. It now says it is waiting, and its files can be opened and browsed as usual.</li>
</ul>
<h2>0.8.3 · October 8, 2026</h2><ul>
<li>New: Recover on This Mac. For a disk unplugged from Windows without “Safely Remove Hardware”, click “Recover on This Mac…”: Volisle checks it read-only first, then completes the unfinished changes the way Windows would; if they can’t be replayed, it turns on writing only after confirming the disk is consistent and you agree to give up Windows’ last unfinished changes. Everything changed is backed up first, and the disk is put back if any step fails. When a Windows PC is at hand, ejecting the disk there is still the safest fix.</li>
<li>New: “Keep the Mac awake while copying” in Settings (on by default).</li>
<li>A redesigned installer window: drag Volisle to Applications to install.</li>
<li>Disks taken by another NTFS tool (TT NTFS, xntfs, macFUSE and others) now show which tool has them and three steps to hand them to Volisle.</li>
<li>“Check on This Mac” now also checks how disk space is allocated.</li>
<li>The background component is retried when it can’t be reached, and diagnostics include the background service’s state.</li>
</ul>
<h2>0.8.2 · October 7, 2026</h2><ul>
<li>New: runs on macOS 15.4 or later (previously 26.4). Automatic write access, copying, resuming after an unplug, recovery files, formatting and BitLocker disks were verified on macOS 15.6.1; physical USB drives on macOS 15 haven’t been tested yet, so please report any problems.</li>
<li>Fixed: files copied onto an NTFS disk by Volisle sometimes didn’t appear in Finder.</li>
<li>When a copy finishes, click Show in Finder to select the copied items.</li>
<li>With automatic write access turned off, an unfinished copy now turns writing back on for its disk and continues after the disk is plugged in again.</li>
<li>Pausing a copy no longer resets its progress; when resuming, one progress bar shows the check of what was already copied, then the rest.</li>
<li>If the same file keeps failing to read or write, automatic resuming stops and Volisle explains why instead of retrying endlessly.</li>
<li>When another NTFS tool (such as TT NTFS, macFUSE / NTFS-3G, Paragon or Tuxera) has taken a disk, Volisle now lists it, says which tool has it and how to hand it over, instead of saying nothing.</li>
<li>“Can’t write? Check why” and diagnostics now read the errors the drive itself reports, telling bad sectors apart from an unsteady cable, port or power supply.</li>
<li>Dialogs now follow the System Settings style; Volisle quits normally while the write check, diagnostics, copy or recovery windows are open; switching back to Volisle no longer refreshes everything.</li>
</ul>
<h2>0.8.0 · October 6, 2026</h2><ul>
<li>New: resumable copies. On a disk with write access, choose Copy to This Disk… (or drag items into the Volisle window). After a disconnection, ejection or app exit, Volisle checks the existing content before continuing once the disk is connected again and write access has been safely restored.</li>
<li>Before continuing, Volisle compares what is already on the disk with the originals block by block and carries on from where they match; files finished in the minute or so before an unplug are checked again, and anything rolled back is copied again. A file takes its name on the disk only once it’s complete, and a file it replaces stays intact until then. If a file can’t be read or the disk refuses a name, the copy pauses and you can skip that item.</li>
<li>Help now explains what to do if a disk was unplugged during a copy: when to choose Skip or Replace in Finder, and how to resume by file with rsync.</li>
<li>Fixed: after a disk was unplugged in the middle of a copy, some USB drives stayed read-only when connected again (“the file system extension didn’t turn on writing”). Volisle now recognizes partially written data from an interrupted write and restores the last consistent state before enabling write access when safety checks pass. If the checks fail, the disk stays read-only and Volisle explains why.</li>
<li>Fixed: if a write fails while you are pausing a copy, your pause choice is kept. Click Continue to resume after the disk recovers. Paused progress now explains the size of completed files and that unfinished content will be checked before continuing.</li>
<li>If this version cannot read the format of write recovery records, Volisle now explains the incompatibility, keeps the disk read-only and preserves the original records for recovery with a compatible version.</li>
<li>If a disk can’t be written to, select it and click “Can’t write? Check why” to check the background component, Full Disk Access, the file system extension, the disk itself and why the last attempt failed, with what to do for each; messages now also name the actual reason. Exported diagnostics include recent operation results and Volisle’s activity log with paths, names and identifiers removed, so a report shows where things stopped.</li>
</ul>
<h2>0.7.0 · October 6, 2026</h2><ul>
<li>Stable release: a full review fixed a set of rare problems that could leave a disk read-only for good, stuck, or impossible to eject. Updating is recommended for everyone.</li>
<li>File names now work both ways with Windows: names with ? : * &quot; &lt; &gt; | \ or ending in a space or period open and delete normally in Windows, and names written by other systems with accented letters or East Asian characters, which listed but wouldn’t open, now open.</li>
<li>After a disk read or write error while writing, Restore Read-Only now works and writing can be turned on again, instead of getting stuck verifying or failing to eject.</li>
<li>Check on This Mac no longer reports a read error (a bad sector, or an unstable cable or port) as damaged file records, and adds a line of technical details when a check doesn’t pass; it no longer clears the flag when Windows maintenance didn’t finish, and disks with directory junctions can now be checked.</li>
<li>Faster: large files read at about 100 MB/s and write at about 50 MB/s, folders with tens of thousands of files open at once, and deleting many files is dozens of times faster.</li>
<li>Copying files with the hidden attribute no longer stops partway; messages such as no space, name already exists, and folder not empty are more precise; new dot files are hidden in Windows too.</li>
<li>With a BitLocker disk unlocked, updates and quitting Volisle work normally, and BitLocker disks can be ejected from the menu bar; Erase selects the disk chosen in the sidebar and shows its size and device name.</li>
<li>Disks that can only be read (write-protected, not USB, or without a partition table) now say why; refreshing the disk list no longer turns writing back on for a disk you set to read-only; launching at login no longer opens the main window.</li>
</ul>
<h2>0.6.1 · October 5, 2026</h2><ul>
<li>Fixes a drive that was unplugged and quickly reconnected sometimes not getting write access, and sometimes disappearing from Finder until Volisle was reopened. Volisle now waits for macOS to finish mounting the drive first; if turning on writing still fails, the drive stays available read-only.</li>
</ul>
<h2>0.6.0 · October 5, 2026</h2><ul>
<li>New: BitLocker-encrypted drives can now be written to. Unlock with the password or 48-digit recovery key, then copy, change and delete files in Finder, with the same unplug protection as other NTFS drives. A drive that needs a check, comes from a hibernated Windows, or wasn’t ejected safely opens read-only, with the reason shown.</li>
<li>A regular NTFS drive and a BitLocker drive can be written to at the same time.</li>
<li>A BitLocker drive unplugged while unlocked can be unlocked again when reconnected.</li>
<li>When another disk is selected, the bottom bar names the disk that is read-write.</li>
</ul>
<h2>0.5.8 · October 5, 2026</h2><ul>
<li>Important fix: drives formatted by Windows 11 were marked as needing a check after Volisle wrote to them, so they came back read-only; if the drive was ejected soon after writing, files just written could be rolled back on the next connection. Please update.</li>
<li>Drives that already show “needs check” because of this recover on their own when reconnected after updating. If one stays read-only, choose “Check on This Mac…” once, or check it in Windows and eject it safely.</li>
</ul>
<h2>0.5.7 · October 5, 2026</h2><ul>
<li>Settings › About now has links to the website, help, feedback, and “Buy Me a Milk Tea”. The Help menu opens the help and feedback pages too.</li>
<li>New “Support Volisle” page on the website. Volisle stays free and open source; tips are optional and never unlock anything.</li>
</ul>
<h2>0.5.6 · October 5, 2026</h2><ul>
<li>Fixes the disk list and window contents sometimes shifting under the title bar and overlapping the window buttons (often after opening at login).</li>
<li>Clearer setup step 2: turn on “Volisle NTFS” in the File System Extensions list; you can ignore the “FSKit Modules” switch on the By App page. If the switch won’t turn on, the guide now says what to try.</li>
<li>When a disk is marked as needing a check, “Check on This Mac…” is now in the disk details and the More menu, and stays there after Volisle restarts.</li>
</ul>
<h2>0.5.5 · October 4, 2026</h2><ul>
<li>Fixes stale old content appearing in a file after unplugging mid-copy, caused by data lost from the drive’s own write cache. Volisle now keeps about 20 seconds of recovery records and rolls all of it back after an unplug; if you unplug without ejecting, copy anything from the last 20 seconds or so again.</li>
<li>Fixes a just-connected disk sometimes staying read-only when macOS was still mounting it. Volisle now retries shortly afterwards.</li>
</ul>
<h2>0.5.4 · October 4, 2026</h2><ul>
<li>Fixes a just-connected disk getting mounted twice—read-only by macOS and for writing by Volisle—which left “Volisle hasn’t confirmed the disk is writable” on screen and “Return to Read-Only” unable to finish.</li>
<li>Fixes a full disk refusing every change afterwards (even deleting files) and coming back read-only next time. Running out of space now just reports it; delete files to keep writing.</li>
<li>Fixes the bottom message bar covering the sidebar’s Settings button.</li>
<li>Note: testing showed that unplugging mid-copy can lose data still in the drive’s own write cache, leaving the file being copied incomplete or wrong. Eject before unplugging; the next version keeps more recovery records after an unplug.</li>
</ul>
<h2>0.5.3 · October 3, 2026</h2><ul>
<li>Fixes disks that stayed read-only on the Mac after a write was interrupted there (for example, unplugged without ejecting) and the disk was then used in Windows. Volisle now checks the disk as it is; if it’s marked as needing a check, use “Check on This Mac…” or check it in Windows. The leftover recovery records are no longer used to roll back, so nothing Windows wrote is overwritten.</li>
</ul>
<h2>0.5.2 · October 3, 2026</h2><ul>
<li>A new setup guide walks you through three steps on first launch: allow Volisle in the background, turn on its file system extension, and allow it to read disks. Each step has a button that opens the right System Settings page and ticks itself once the switch is on.</li>
<li>Volisle now checks that Full Disk Access is on. Before, setup could say it was complete without it, and the permission error only appeared once a disk was connected.</li>
<li>Fixes Volisle not quitting—and possibly holding up logout or shutdown—while the setup window is open.</li>
</ul>
<h2>0.5.1 · October 3, 2026</h2><ul>
<li>Faster large-file writes: copying large files to NTFS disks is about 60% faster (from about 25 MB/s to about 42 MB/s on a 2 TB USB drive). Automatic recovery after an interrupted write works as before.</li>
<li>When write access can’t be turned on, Volisle now says why and what to do, instead of only “couldn’t verify the current disk”.</li>
<li>Fixes used space showing as zero in Finder and Disk Utility while a disk is writable.</li>
<li>Diagnostics reports now include how disks are connected and the result of the last operation.</li>
</ul>
<h2>0.5.0 · September 30, 2026</h2><ul>
<li>Supports BitLocker-encrypted Windows disks: they appear in the sidebar as “BitLocker · Locked”. Unlock with the password or 48-digit recovery key to view and copy files in Finder, read-only; choose Lock or eject when you’re done.</li>
<li>Works with fully encrypted NTFS volumes from Windows 7 and later (XTS-AES or AES-CBC, 128 or 256-bit). Disks still being encrypted or decrypted, and system disks protected only by a TPM, aren’t supported yet.</li>
<li>The password is used only for that unlock and isn’t saved. Volisle never writes to BitLocker disks.</li>
</ul>
<h2>0.4.0 · September 29, 2026</h2><ul>
<li>New “Erase Disk…” (More menu): erase an external USB disk (GUID or MBR) or a single Windows data partition as NTFS, with write access turned on afterward. Internal disks, the startup disk, and disks with a mounted Mac volume aren’t offered.</li>
<li>Fixes “one or more items can’t be copied” when copying downloaded files to an NTFS disk.</li>
<li>Supports symbolic links, so app bundles such as macOS installers copy completely. On Windows these links appear as small system files that back up normally.</li>
<li>No Windows PC needed to lift read-only: when a disk is only marked as needing a check, choose “Check on This Mac…”. Volisle reads every file and folder record and clears the mark only if nothing is wrong; disks from a hibernated Windows or one that didn’t eject safely still need Windows. This isn’t the same as a full disk check in Windows.</li>
<li>Diagnostics reports show the actual version.</li>
</ul>
<h2>0.3.3 · September 28, 2026</h2><ul>
<li>Adds an English interface: Volisle follows your system language, showing English on English and other non-Chinese systems while Chinese systems stay in Chinese. The main window, Settings, menu bar, confirmations, messages and errors, and the diagnostics report are all translated.</li>
<li>The read-write engine and background component code are the same as in 0.3.2.</li>
</ul>
<h2>0.3.2 · September 27, 2026</h2><ul>
<li>The app name follows the system language: “盘屿” on Chinese systems and “Volisle” in English and other languages—consistent across Finder, the Dock, Launchpad, and the menu bar.</li>
<li>The file system extension likewise appears as “盘屿 NTFS” or “Volisle NTFS” in System Settings.</li>
<li>The interface was still Chinese-only at the time; the read-write engine and background component code were the same as in 0.3.1.</li>
</ul>
<h2>0.3.1 · September 27, 2026</h2><ul>
<li>The sidebar always shows the disk list; the collapse button was removed so content no longer jumps when the sidebar appears.</li>
<li>While another NTFS disk has write access, a second disk now explains that only one disk can be writable at a time, and that it turns writable automatically once the first is ejected.</li>
<li>The whole “NTFS Engine” row in Settings can be clicked to expand it.</li>
<li>The read-write engine and background component are the same as in 0.3.0.</li>
</ul>
<h2>0.3.0 · September 26, 2026 · First release</h2><ul>
<li>Connected NTFS disks are checked and made writable automatically, even with the window closed.</li>
<li>Edit and save directly from apps such as TextEdit, including replacing a file with the same name.</li>
<li>Every write is recorded: after unplugging or a crash, the disk returns to its last complete state the next time it connects.</li>
<li>A setup guide appears on first launch, with a direct link to the extension switch in System Settings.</li>
<li>Windows file permissions are preserved; files created on the Mac inherit their folder’s permissions.</li>
<li>Much faster writes on large drives (about 37 MB/s measured on a 2 TB drive).</li>
<li>If Windows didn’t eject safely, is hibernated, or the disk needs a check, the disk stays read-only with an explanation and what to do.</li>
<li>Windows system folders are hidden; the sidebar lists only NTFS disks; adds ⌘O to open in Finder, ⌘E to eject, and ⌘I for disk details.</li>
</ul>
<h2>0.2.0 · September 2026 · Not released</h2><ul><li>Connected the signed file system extension and background component, and verified reading and writing a 2 TB USB NTFS drive.</li><li>Added automatic updates, a menu bar item, and safe ejecting.</li></ul>
<h2>0.1.0 · September 2026 · Not released</h2><ul><li>Chose the NTFS engine and built the native interface and the first version of this website.</li></ul>
</ArticlePage>; }
