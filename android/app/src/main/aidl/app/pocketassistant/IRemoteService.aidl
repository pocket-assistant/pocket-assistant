// One call into the process Shizuku started with the shell UID.
package app.pocketassistant;

interface IRemoteService {
    // Runs "sh -c command"; returns JSON {exit,out,err,timedOut} and never throws.
    String exec(String command, int timeoutMs);
}