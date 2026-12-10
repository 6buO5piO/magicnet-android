package best.lmm.magicnet.keeper;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.NetworkRequest;
import android.os.Build;
import android.os.IBinder;
import android.util.Log;

/**
 * Holds a permanent ConnectivityManager request for the cellular MMS PDN
 * (NET_CAPABILITY_MMS) so the framework keeps that data network alive for
 * MagicNet's per-network socket binding (android_network_tcp: "mms").
 *
 * This is the root-module equivalent of the NB4A MmsNetworkKeeper: the PDN
 * only exists while some process holds this request, and MagicNet's daemon
 * runs outside the app sandbox where requestNetwork is unreachable.
 */
public class KeeperService extends Service {
    private static final String TAG = "MagicNetKeeper";
    private static final String CHANNEL_ID = "mms-keeper";

    private ConnectivityManager cm;
    private ConnectivityManager.NetworkCallback callback;

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    @Override
    public void onCreate() {
        super.onCreate();
        startForegroundNotification();
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        startForegroundNotification();
        holdRequest();
        return START_STICKY;
    }

    private void startForegroundNotification() {
        NotificationManager nm = getSystemService(NotificationManager.class);
        Notification.Builder builder;
        if (Build.VERSION.SDK_INT >= 26) {
            NotificationChannel channel = new NotificationChannel(
                    CHANNEL_ID, "MMS PDN keeper", NotificationManager.IMPORTANCE_LOW);
            nm.createNotificationChannel(channel);
            builder = new Notification.Builder(this, CHANNEL_ID);
        } else {
            builder = new Notification.Builder(this);
        }
        builder.setContentTitle("MagicNet MMS keeper")
                .setContentText("Holding the MMS PDN alive for APN binding")
                .setSmallIcon(android.R.drawable.stat_sys_data_bluetooth)
                .setOngoing(true);
        startForeground(1, builder.build());
    }

    private synchronized void holdRequest() {
        if (callback != null) {
            return;
        }
        cm = (ConnectivityManager) getSystemService(Context.CONNECTIVITY_SERVICE);
        NetworkRequest request = new NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR)
                .addCapability(NetworkCapabilities.NET_CAPABILITY_MMS)
                .build();
        callback = new ConnectivityManager.NetworkCallback() {
            @Override
            public void onAvailable(Network network) {
                Log.i(TAG, "MMS PDN available: " + network);
            }

            @Override
            public void onLost(Network network) {
                Log.i(TAG, "MMS PDN lost: " + network);
            }
        };
        cm.requestNetwork(request, callback);
        Log.i(TAG, "holding MMS PDN request");
    }

    @Override
    public synchronized void onDestroy() {
        if (cm != null && callback != null) {
            try {
                cm.unregisterNetworkCallback(callback);
            } catch (Exception ignored) {
            }
            callback = null;
        }
        super.onDestroy();
    }
}
