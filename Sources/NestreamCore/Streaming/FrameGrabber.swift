import Foundation

/// Writes a JPEG of the camera at a fixed interval, for the app's still preview.
///
/// go2rtc's `frame.jpeg` waits for the next keyframe (every 2 seconds on Nest),
/// so it cannot refresh faster than that. Decoding the stream continuously with
/// FFmpeg gives a frame exactly at the requested interval.
public actor FrameGrabber {
    private let paths: AppPaths
    private let log: LogFile
    private var process: ChildProcess?
    private var current: (input: String, interval: TimeInterval, size: FrameSize)?

    public init(paths: AppPaths, log: LogFile) {
        self.paths = paths
        self.log = log
    }

    public nonisolated var frameURL: URL { paths.previewFrameFile }

    /// Starts FFmpeg, or restarts it when the source, interval or size changed or it exited.
    public func ensureRunning(input: String, interval: TimeInterval, size: FrameSize, ffmpegURL: URL) throws {
        if process?.isRunning == true, current?.input == input, current?.interval == interval, current?.size == size {
            return
        }
        if let process {
            process.terminate()
            self.process = nil
        }
        try paths.createDirectories()
        process = try ChildProcess(
            name: "frames",
            executable: ffmpegURL,
            arguments: FFmpegCommand.frameArguments(input: input, interval: interval, size: size, output: frameURL.path),
            log: log
        )
        current = (input, interval, size)
        PIDFile.record([process], at: paths.previewFramePIDFile)
    }

    public func stop() async {
        await process?.stop(timeout: .seconds(3))
        process = nil
        current = nil
        try? FileManager.default.removeItem(at: paths.previewFramePIDFile)
        try? FileManager.default.removeItem(at: frameURL)
    }

    public nonisolated static func killLeftovers(paths: AppPaths) {
        PIDFile.killLeftovers(at: paths.previewFramePIDFile)
        try? FileManager.default.removeItem(at: paths.previewFrameFile)
    }
}
