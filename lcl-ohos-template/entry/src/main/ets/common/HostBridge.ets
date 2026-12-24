// Host command dispatcher: libwlhost.so -> ArkTS.
//
// Flow:
//   Pascal (Pascal UI thread) -> HostShowFilePicker / HostFileIo
//     -> host command TSFN -> setHostCommandCallback callback (JS thread)
//     -> HostBridge.dispatch()
//          type 4 (HC_FILE_PICKER) -> FilePicker.showFilePicker()
//          type 5 (HC_FILE_IO)     -> FileIo.handleFileIo()
//     -> wlhost.notifyFilePickerResult / wlhost.notifyFileIoResult
//     -> Pascal WLSystemPump / blocked HostFileIo waiter.

import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import wlhost from 'libwlhost.so';
import { FileIo } from './FileIo';
import { showFilePicker } from './FilePicker';
import { DragBridge } from './DragBridge';
import { DndStaging } from './DndStaging';
import {
  HostCommand, HC_FILE_PICKER, HC_FILE_IO, HC_DRAG_START, HC_DND_STAGE
} from './HostCommand';

const DOMAIN = 0x0000;
const TAG = 'LCLBridge';

export class HostBridge {
  private static ctx: common.UIAbilityContext | null = null;

  static setContext(ctx: common.UIAbilityContext): void {
    HostBridge.ctx = ctx;
  }

  // Registered from Index.aboutToAppear().  Called on every (re)appearance:
  // wlhost.stop() releases the command TSFN, so a single-shot guard would
  // leave a rebuilt page without a callback.
  static register(): void {
    wlhost.setHostCommandCallback((cmd: HostCommand) => {
      HostBridge.dispatch(cmd);
    });
    hilog.info(DOMAIN, TAG, 'host command callback registered');
  }

  private static dispatch(cmd: HostCommand): void {
    try {
      if (cmd.type === HC_FILE_PICKER) {
        const ctx = HostBridge.ctx;
        if (ctx === null) {
          hilog.error(DOMAIN, TAG,
            'picker req=%{public}d: context not set', cmd.reqId);
          HostBridge.failPicker(cmd.reqId);
          return;
        }
        showFilePicker(ctx, cmd.reqId, cmd.x, cmd.payload).catch((err: Error) => {
          hilog.error(DOMAIN, TAG,
            'picker req=%{public}d rejected: %{public}s',
            cmd.reqId, err.message);
          HostBridge.failPicker(cmd.reqId);
        });
      } else if (cmd.type === HC_FILE_IO) {
        FileIo.handleFileIo(cmd);
      } else if (cmd.type === HC_DRAG_START) {
        DragBridge.startDrag(cmd.windowId ?? 0, cmd.sessionId ?? 0,
                             cmd.payload ?? '', cmd.extra ?? '');
      } else if (cmd.type === HC_DND_STAGE) {
        DndStaging.handleCommand(cmd);
      } else {
        hilog.warn(DOMAIN, TAG, 'unknown host command type=%{public}d', cmd.type);
      }
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'dispatch type=%{public}d failed: %{public}s',
        cmd.type, JSON.stringify(e));
      if (cmd.type === HC_FILE_PICKER) {
        HostBridge.failPicker(cmd.reqId);
      } else if (cmd.type === HC_FILE_IO) {
        HostBridge.failFileIo(cmd.reqId);
      } else if (cmd.type === HC_DRAG_START) {
        const sid = cmd.sessionId ?? 0;
        if (sid > 0) {
          try { wlhost.notifyDragEnd(sid, 2); } catch (_e) {}
        }
      } else if (cmd.type === HC_DND_STAGE) {
        HostBridge.failDndStage(cmd.reqId);
      }
    }
  }

  private static failDndStage(reqId: number): void {
    try {
      wlhost.notifyDndStageResult(reqId, '{"code":-2,"errCode":0}');
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'stage fallback notify failed: %{public}s',
        JSON.stringify(e));
    }
  }

  private static failPicker(reqId: number): void {
    try {
      wlhost.notifyFilePickerResult(reqId, '{"uris":[],"code":-2}');
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'picker fallback notify failed: %{public}s',
        JSON.stringify(e));
    }
  }

  private static failFileIo(reqId: number): void {
    try {
      wlhost.notifyFileIoResult(reqId,
        '{"code":-2,"errCode":0,"handle":0,"n":0,"size":-1}');
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'fileio fallback notify failed: %{public}s',
        JSON.stringify(e));
    }
  }
}
