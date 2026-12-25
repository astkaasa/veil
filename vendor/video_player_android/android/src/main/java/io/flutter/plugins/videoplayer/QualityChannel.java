package io.flutter.plugins.videoplayer;

import android.util.LongSparseArray;
import androidx.media3.common.C;
import androidx.media3.common.MediaItem;
import androidx.media3.common.TrackSelectionOverride;
import androidx.media3.common.TrackSelectionParameters;
import androidx.media3.common.Tracks;
import androidx.media3.exoplayer.ExoPlayer;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;
import java.util.ArrayList;
import java.util.TreeSet;

/** Veil extension: read the prepared player's video tracks, preserving audio,
 * subtitles and URL resolution inside Media3. Zero restores adaptive selection. */
final class QualityChannel {
  private final MethodChannel channel;

  QualityChannel(BinaryMessenger messenger, LongSparseArray<VideoPlayer> players) {
    channel = new MethodChannel(messenger, "veil/tracks");
    channel.setMethodCallHandler((call, reply) -> {
      String uri = call.argument("uri");
      // Most recent matching controller wins when a detail route is reopened.
      for (int i = players.size() - 1; i >= 0; --i) {
        ExoPlayer player = players.valueAt(i).exoPlayer;
        if (player == null) continue;
        MediaItem item = player.getCurrentMediaItem();
        if (item == null || item.localConfiguration == null
            || !item.localConfiguration.uri.toString().equals(uri)) continue;
        if ("duration".equals(call.method)) {
          reply.success(Math.max(0L, player.getDuration()));
          return;
        }
        if ("seek".equals(call.method)) {
          Number position = call.argument("position");
          boolean allowed = position != null && position.longValue() >= 0
              && player.isCurrentMediaItemSeekable() && !player.isCurrentMediaItemLive()
              && player.isCommandAvailable(androidx.media3.common.Player.COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM);
          if (allowed) player.seekTo(position.longValue());
          reply.success(allowed);
          return;
        }
        Integer target = call.argument("height");
        TreeSet<Integer> sizes = new TreeSet<>();
        TrackSelectionOverride selected = null;
        int best = Integer.MIN_VALUE;
        for (Tracks.Group group : player.getCurrentTracks().getGroups()) {
          if (group.getType() != C.TRACK_TYPE_VIDEO) continue;
          for (int j = 0; j < group.length; j++) {
            if (!group.isTrackSupported(j)) continue;
            int height = group.getTrackFormat(j).height;
            if (height <= 0) continue;
            sizes.add(height);
            int rate = group.getTrackFormat(j).bitrate;
            if (target != null && target == height && rate > best) {
              selected = new TrackSelectionOverride(group.getMediaTrackGroup(), j);
              best = rate;
            }
          }
        }
        if ("list".equals(call.method)) {
          reply.success(new ArrayList<>(sizes));
        } else if ("select".equals(call.method) && target != null) {
          if (target != 0 && selected == null) { reply.success(false); return; }
          TrackSelectionParameters.Builder builder = player.getTrackSelectionParameters()
              .buildUpon().clearOverridesOfType(C.TRACK_TYPE_VIDEO);
          if (selected != null) builder.setOverrideForType(selected);
          player.setTrackSelectionParameters(builder.build());
          reply.success(true);
        } else {
          reply.notImplemented();
        }
        return;
      }
      reply.success(null);
    });
  }

  void detach() { channel.setMethodCallHandler(null); }
}
