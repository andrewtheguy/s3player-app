# Known limitations

Rare timing cases in sign-out and progress sync that are accepted, not handled:

- **A late response from an earlier session.** A 401 or 400 that arrives for a request made before a sign-out ends the current session, even if it is a new one on another host.
- **A version change between the progress lookup and the audio download.** The audio downloader does not treat a 400 as a version mismatch. It reports a download failure, and the next API request ends the session.
- **Switching episodes twice in quick succession.** Switching from one episode to another saves the outgoing episode's position before the new one loads. Picking a third episode while that save is still in flight cancels it, and the cancelled save is dropped, not queued. The replacement then saves the outgoing episode again, but its player has already been stopped, so the position it writes is zero and that episode restarts from the beginning.
- **Switching episodes while a completion is still being saved.** Switching away from a completed episode skips the save of its position, so it stays completed. That holds only once the server has confirmed the completion. Picking another episode while "Mark as completed" is still in flight saves the outgoing position as not completed, and if that write lands last the episode returns to Continue listening.
- **A save that fails after sign-out.** Only the periodic save is cancelled by sign-out. A save started by a pause, a seek, or marking an episode completed keeps running, and if it then fails for a network reason its position is queued after sign-out cleared the queue. The first successful save after the next sign-in sends it to whichever host is then in use.
- **Progress writes that finish out of order.** A queued write is dated when it fails, not when it was made, so an older write that fails after a newer one was sent is still flushed later.
