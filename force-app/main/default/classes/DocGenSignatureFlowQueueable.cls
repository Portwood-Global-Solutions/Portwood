/**
 * Creates the signature requests that "Portwood: Create Signature Request" could
 * not fit into the Flow's own transaction (see DocGenSignatureFlowAction.generate).
 *
 * Runs as the user who ran the Flow, so record data is still read with that
 * user's access. Each job creates as many requests as its own limits allow (at
 * least one), in input order, then chains a new job for the rest. Failures are
 * logged through DocGenErrorLogger because no Flow is waiting for the result.
 */
public with sharing class DocGenSignatureFlowQueueable implements Queueable {
    private final List<DocGenSignatureFlowAction.Request> pending;

    public DocGenSignatureFlowQueueable(List<DocGenSignatureFlowAction.Request> pending) {
        this.pending = pending == null
            ? new List<DocGenSignatureFlowAction.Request>()
            : new List<DocGenSignatureFlowAction.Request>(pending);
    }

    public void execute(QueueableContext context) {
        Integer done = 0;
        while (done < pending.size() && (done == 0 || DocGenSignatureFlowAction.hasRoomForAnotherRequest())) {
            DocGenSignatureFlowAction.processQueued(pending[done]);
            done++;
        }
        if (done < pending.size()) {
            List<DocGenSignatureFlowAction.Request> rest = new List<DocGenSignatureFlowAction.Request>();
            for (Integer i = done; i < pending.size(); i++) {
                rest.add(pending[i]);
            }
            System.enqueueJob(new DocGenSignatureFlowQueueable(rest));
        }
    }
}
