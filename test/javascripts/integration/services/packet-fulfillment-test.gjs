import { getOwner } from "@ember/owner";
import { click, fillIn, render, settled } from "@ember/test-helpers";
import { module, test } from "qunit";
import ModalContainer from "discourse/components/modal-container";
import { setupRenderingTest } from "discourse/tests/helpers/component-test";
import pretender, {
  parsePostData,
  response,
} from "discourse/tests/helpers/create-pretender";
import selectKit from "discourse/tests/helpers/select-kit-helper";

module(
  "Integration | Service | packet-fulfillment | mark as shipped",
  function (hooks) {
    setupRenderingTest(hooks);

    hooks.beforeEach(async function () {
      this.requests = [];
      this.completions = [];
      pretender.post("/vzekc-verlosung/packets/42/mark-shipped", (request) => {
        this.requests.push(parsePostData(request.requestBody));
        return response({ winners: [{ instance_number: 1 }] });
      });

      await render(<template><ModalContainer /></template>);
      getOwner(this)
        .lookup("service:packet-fulfillment")
        .markEntryAsShipped(
          42,
          { username: "winner", instance_number: 1 },
          {
            packetTitle: "Printer",
            onComplete: (result) => this.completions.push(result),
          }
        );
      await settled();
    });

    test("closing the modal with the x completes without a result", async function (assert) {
      await click(".mark-shipped-modal .modal-close");

      assert.deepEqual(this.completions, [null]);
      assert.deepEqual(this.requests, []);
    });

    test("confirming completes once with the updated winners", async function (assert) {
      await fillIn(".mark-shipped-modal .tracking-info-input", "DHL 123");
      await click(".mark-shipped-modal .btn-primary");

      assert.deepEqual(this.completions, [
        { winners: [{ instance_number: 1 }] },
      ]);
      assert.deepEqual(this.requests, [
        { instance_number: "1", tracking_info: "DHL 123" },
      ]);
    });
  }
);

module(
  "Integration | Service | packet-fulfillment | transfer",
  function (hooks) {
    setupRenderingTest(hooks);

    hooks.beforeEach(async function () {
      this.requests = [];
      pretender.get("/u/search/users", () =>
        response({ users: [{ username: "newowner", avatar_template: "" }] })
      );
      pretender.post("/vzekc-verlosung/packets/42/transfer", (request) => {
        this.requests.push(parsePostData(request.requestBody));
        return response({ winners: [{ username: "newowner" }] });
      });

      await render(<template><ModalContainer /></template>);
      this.transfer = getOwner(this)
        .lookup("service:packet-fulfillment")
        .transferEntry(
          42,
          { username: "winner", instance_number: 1 },
          { packetTitle: "Printer" }
        );
      await settled();
    });

    test("closing the modal with the x returns null", async function (assert) {
      await click(".transfer-packet-modal .modal-close");

      assert.strictEqual(await this.transfer, null);
      assert.deepEqual(this.requests, []);
    });

    test("submits the chosen member and the reason", async function (assert) {
      assert.dom(".transfer-packet-modal .btn-primary").isDisabled();

      const chooser = selectKit(".transfer-recipient-chooser");
      await chooser.expand();
      await chooser.fillInFilter("newowner");
      await chooser.selectRowByValue("newowner");
      await fillIn(".transfer-reason-input", "Too far away");
      await click(".transfer-packet-modal .btn-primary");

      assert.deepEqual(await this.transfer, {
        winners: [{ username: "newowner" }],
      });
      assert.deepEqual(this.requests, [
        {
          instance_number: "1",
          username: "newowner",
          reason: "Too far away",
        },
      ]);
    });
  }
);
