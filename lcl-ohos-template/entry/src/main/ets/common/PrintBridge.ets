// Print bridge between the Pascal print backend (lib<APP>.so / OSPrinters)
// and the OHOS system print service.
//
// Flow:
//   Pascal TOHOSPrinter.DoEndDoc
//     -> libwlhost.so wlhost_print_submit(json)
//     -> window event TSFN callback (Index.ets) -> PrintBridge.handleWindowEvent()
//     -> print.print(jobName, PrintDocumentAdapter, PrintAttributes, ctx)
//        (falls back to print.print(uris, ctx) when the adapter overload is
//        rejected by the device)
//     -> system print preview / printer selection / PDF Printer
//     -> wlhost.printResult(jobId, state, ok, error) -> host event queue
//     -> Pascal WLSystemPump -> TOHOSPrinter.OnPrintJobResult
//
// The submitted PDF already has its final page size/orientation; the adapter
// copies that PDF into the file descriptor supplied by the print framework
// each time the layout is requested and reports the job state back.

import { common } from '@kit.AbilityKit';
import { BusinessError, print } from '@kit.BasicServicesKit';
import { fileUri, fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import wlhost from 'libwlhost.so';

const DOMAIN = 0x0000;
const TAG = 'LCLPrint';

interface PrintSubmitMessage {
  type?: string;
  id?: number;
  title?: string;
  files?: Array<string>;
  copies?: number;
  directionMode?: number;
  colorMode?: number;
  duplexMode?: number;
  pageFrom?: number;
  pageTo?: number;
  paper?: string;
}

export class PrintBridge {
  private static ctx: common.UIAbilityContext | null = null;

  static setContext(ctx: common.UIAbilityContext): void {
    PrintBridge.ctx = ctx;
  }

  /** Called from the single wlhost.setWindowEventCallback hook (Index.ets).
   *  Returns true when the event was a print request and was consumed. */
  static handleWindowEvent(json: string): boolean {
    let msg: PrintSubmitMessage | null = null;
    try {
      const parsed = JSON.parse(json) as PrintSubmitMessage;
      if (parsed === null || parsed === undefined || parsed.type !== 'printSubmit') {
        return false;
      }
      msg = parsed;
    } catch (_e) {
      return false;
    }
    PrintBridge.submitPrint(msg).catch((err: Error) => {
      hilog.error(DOMAIN, TAG, 'submitPrint threw: %{public}s', err.message);
    });
    return true;
  }

  private static report(jobId: number, state: string, ok: boolean, error: string): void {
    hilog.info(DOMAIN, TAG, 'report id=%{public}d state=%{public}s ok=%{public}s err=%{public}s',
      jobId, state, ok ? 'true' : 'false', error);
    try {
      wlhost.printResult(jobId, state, ok, error);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'printResult failed: %{public}s', JSON.stringify(e));
    }
  }

  private static errorText(e: Object | null | undefined): string {
    if (e === null || e === undefined) {
      return 'unknown error';
    }
    const be = e as BusinessError;
    if (be !== null && be !== undefined && typeof be.message === 'string' && be.message.length > 0) {
      const code = (typeof be.code === 'number') ? be.code : 0;
      return `code=${code} ${be.message}`;
    }
    return JSON.stringify(e);
  }

  private static buildAttributes(msg: PrintSubmitMessage): print.PrintAttributes {
    const attrs: print.PrintAttributes = {};
    if (typeof msg.copies === 'number' && msg.copies >= 1) {
      attrs.copyNumber = Math.min(9999, Math.floor(msg.copies));
    }
    if (typeof msg.pageFrom === 'number' && msg.pageFrom >= 1) {
      const range: print.PrintPageRange = { startPage: Math.floor(msg.pageFrom) };
      if (typeof msg.pageTo === 'number' && msg.pageTo >= msg.pageFrom) {
        range.endPage = Math.floor(msg.pageTo);
      }
      attrs.pageRange = range;
    }
    if (msg.directionMode === 1) {
      attrs.directionMode = print.PrintDirectionMode.DIRECTION_MODE_PORTRAIT;
    } else if (msg.directionMode === 2) {
      attrs.directionMode = print.PrintDirectionMode.DIRECTION_MODE_LANDSCAPE;
    } else {
      attrs.directionMode = print.PrintDirectionMode.DIRECTION_MODE_AUTO;
    }
    attrs.colorMode = (msg.colorMode === 0) ? print.PrintColorMode.COLOR_MODE_MONOCHROME
                                            : print.PrintColorMode.COLOR_MODE_COLOR;
    if (msg.duplexMode === 1) {
      attrs.duplexMode = print.PrintDuplexMode.DUPLEX_MODE_LONG_EDGE;
    } else if (msg.duplexMode === 2) {
      attrs.duplexMode = print.PrintDuplexMode.DUPLEX_MODE_SHORT_EDGE;
    } else {
      attrs.duplexMode = print.PrintDuplexMode.DUPLEX_MODE_NONE;
    }
    const paper = (typeof msg.paper === 'string') ? msg.paper.toUpperCase() : '';
    if (paper === 'A4') {
      attrs.pageSize = print.PrintPageType.PAGE_ISO_A4;
    } else if (paper === 'LETTER') {
      attrs.pageSize = print.PrintPageType.PAGE_LETTER;
    } else if (paper === 'LEGAL') {
      attrs.pageSize = print.PrintPageType.PAGE_LEGAL;
    }
    return attrs;
  }

  /** Copy the whole PDF file into the file descriptor owned by the print
   *  framework.  Returns true on success. */
  private static copyPdfToFd(path: string, fd: number): boolean {
    const src = fs.openSync(path, fs.OpenMode.READ_ONLY);
    try {
      const stat = fs.statSync(src.fd);
      const total = stat.size;
      if (total <= 0) {
        return false;
      }
      const chunkSize = 64 * 1024;
      const buf = new ArrayBuffer(chunkSize);
      let done = 0;
      while (done < total) {
        const want = Math.min(chunkSize, total - done);
        const n = fs.readSync(src.fd, buf, { length: want });
        if (n <= 0) {
          break;
        }
        const w = fs.writeSync(fd, buf, { length: n });
        if (w <= 0) {
          return false;
        }
        done += n;
      }
      return done === total;
    } finally {
      fs.closeSync(src);
    }
  }

  /** Maps the numeric PrintDocumentAdapterState reported by the framework.
   *  The ArkTS enum only declares 0..4; devices also report the native
   *  Print_JobDocAdapterState values 5 (preview destroyed for canceled) and
   *  6 (preview destroyed for started). */
  private static adapterStateName(state: print.PrintDocumentAdapterState): string {
    switch (Number(state)) {
      case 0: return 'closed';    // PREVIEW_DESTROY
      case 1: return 'succeed';   // PRINT_TASK_SUCCEED
      case 2: return 'fail';      // PRINT_TASK_FAIL
      case 3: return 'cancel';    // PRINT_TASK_CANCEL
      case 4: return 'block';     // PRINT_TASK_BLOCK
      case 5: return 'cancel';    // PREVIEW_ABILITY_DESTROY_FOR_CANCELED
      case 6: return 'closed';    // PREVIEW_ABILITY_DESTROY_FOR_STARTED
      default: return 'unknown';
    }
  }

  private static async submitPrint(msg: PrintSubmitMessage): Promise<void> {
    const jobId = (typeof msg.id === 'number' && msg.id > 0) ? Math.floor(msg.id) : 0;
    if (jobId <= 0) {
      hilog.error(DOMAIN, TAG, 'printSubmit without valid id');
      return;
    }
    const files: Array<string> = [];
    if (msg.files !== undefined && msg.files !== null) {
      for (let i = 0; i < msg.files.length; i++) {
        const p = msg.files[i];
        if (typeof p === 'string' && p.length > 0) {
          files.push(p);
        }
      }
    }
    const title = (typeof msg.title === 'string' && msg.title.length > 0) ? msg.title : 'Document';
    if (files.length === 0) {
      PrintBridge.report(jobId, 'error', false, 'no print file in request');
      return;
    }
    const pdfPath = files[0];
    try {
      if (!fs.accessSync(pdfPath)) {
        PrintBridge.report(jobId, 'error', false, 'print file not found: ' + pdfPath);
        return;
      }
    } catch (e) {
      PrintBridge.report(jobId, 'error', false, 'print file not readable: ' + PrintBridge.errorText(e as Object));
      return;
    }
    if (!canIUse('SystemCapability.Print.PrintFramework')) {
      PrintBridge.report(jobId, 'error', false, 'PrintFramework unavailable on this device');
      return;
    }
    const ctx = PrintBridge.ctx;
    if (ctx === null) {
      PrintBridge.report(jobId, 'error', false, 'UIAbilityContext not set');
      return;
    }
    hilog.info(DOMAIN, TAG, 'submit id=%{public}d title=%{public}s file=%{public}s size=%{public}d',
      jobId, title, pdfPath, fs.statSync(pdfPath).size);

    let finished = false;
    const finalize = (state: string, ok: boolean, error: string): void => {
      if (finished) {
        return;
      }
      finished = true;
      PrintBridge.report(jobId, state, ok, error);
    };
    const notifyState = (state: string, error: string): void => {
      // succeed / fail / cancel / error are final.  'closed' (preview UI
      // destroyed) is informational here: when the preview closes because
      // the job started, the PrintTask callbacks still deliver the outcome.
      if (state === 'succeed' || state === 'fail' || state === 'cancel' ||
          state === 'error') {
        finalize(state, state === 'succeed', error);
      } else {
        PrintBridge.report(jobId, state, true, error);
      }
    };

    // ---- preferred path: PrintDocumentAdapter + PrintAttributes (API 11+) ----
    try {
      const attrs = PrintBridge.buildAttributes(msg);
      const adapter: print.PrintDocumentAdapter = {
        onStartLayoutWrite: (pJobId: string, oldAttrs: print.PrintAttributes,
          newAttrs: print.PrintAttributes, fd: number,
          writeResultCallback: (cbJobId: string, result: print.PrintFileCreationState) => void): void => {
          let ok = false;
          try {
            ok = PrintBridge.copyPdfToFd(pdfPath, fd);
          } catch (e) {
            hilog.error(DOMAIN, TAG, 'adapter write failed: %{public}s', PrintBridge.errorText(e as Object));
            ok = false;
          }
          hilog.info(DOMAIN, TAG, 'adapter layoutWrite job=%{public}s ok=%{public}s newAttrs=%{public}s',
            pJobId, ok ? 'true' : 'false', JSON.stringify(newAttrs));
          if (ok) {
            writeResultCallback(pJobId, print.PrintFileCreationState.PRINT_FILE_CREATED);
          } else {
            writeResultCallback(pJobId, print.PrintFileCreationState.PRINT_FILE_CREATION_FAILED);
            finalize('error', false, 'failed to write PDF to print framework');
          }
        },
        onJobStateChanged: (pJobId: string, state: print.PrintDocumentAdapterState): void => {
          const name = PrintBridge.adapterStateName(state);
          hilog.info(DOMAIN, TAG, 'adapter jobState job=%{public}s raw=%{public}d state=%{public}s',
            pJobId, Number(state), name);
          let err = '';
          if (name === 'fail') {
            err = 'print job failed';
          } else if (name === 'cancel') {
            err = 'print job cancelled';
          }
          notifyState(name, err);
        }
      };
      const task: print.PrintTask = await print.print(title, adapter, attrs, ctx);
      PrintBridge.report(jobId, 'submitted', true, '');
      PrintBridge.hookTask(task, notifyState);
      return;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'adapter print path failed, falling back to files: %{public}s',
        PrintBridge.errorText(e as Object));
    }

    // ---- fallback path: print.print(files, context) ----
    try {
      const uris: Array<string> = [];
      for (let i = 0; i < files.length; i++) {
        uris.push(fileUri.getUriFromPath(files[i]));
      }
      const task: print.PrintTask = await print.print(uris, ctx);
      PrintBridge.report(jobId, 'submitted', true, '');
      PrintBridge.hookTask(task, notifyState);
    } catch (e) {
      finalize('error', false, PrintBridge.errorText(e as Object));
    }
  }

  private static hookTask(task: print.PrintTask,
    notifyState: (state: string, error: string) => void): void {
    try {
      task.on('succeed', () => {
        notifyState('succeed', '');
      });
      task.on('fail', () => {
        notifyState('fail', 'print job failed');
      });
      task.on('cancel', () => {
        notifyState('cancel', 'print job cancelled');
      });
      task.on('block', () => {
        notifyState('block', 'print job blocked');
      });
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'hookTask failed: %{public}s', JSON.stringify(e));
    }
  }
}
