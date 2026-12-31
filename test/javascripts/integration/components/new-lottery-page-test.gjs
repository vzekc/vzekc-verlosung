import { click, render } from "@ember/test-helpers";
import { module, test } from "qunit";
import DialogHolder from "discourse/dialog-holder/components/dialog-holder";
import { setupRenderingTest } from "discourse/tests/helpers/component-test";
import pretender, {
  parsePostData,
  response,
} from "discourse/tests/helpers/create-pretender";
import NewLotteryPage from "discourse/plugins/vzekc-verlosung/discourse/components/new-lottery-page";

const SOURCE = {
  post_id: 42,
  title: "Pinwriter P7",
  raw: "A fine printer\n\n![p7|100x100](upload://abc.jpeg)",
  lottery_title: "Printers",
  lottery_url: "/t/printers/7",
  erhaltungsbericht_required: true,
};

module("Integration | Component | new-lottery-page", function (hooks) {
  setupRenderingTest(hooks);

  hooks.beforeEach(function () {
    this.siteSettings.rich_editor = false;
    this.model = { relotterySource: SOURCE };
    pretender.get("/vzekc-verlosung/donations/pending", () =>
      response({ donations: [] })
    );
    pretender.get("/drafts/new_topic.json", () =>
      response({ draft: null, draft_sequence: 0 })
    );
  });

  test("a won packet prefills the form and is sent as its source", async function (assert) {
    let sent;
    pretender.post("/vzekc-verlosung/lotteries", (request) => {
      sent = request.requestHeaders["Content-Type"]?.includes("json")
        ? JSON.parse(request.requestBody)
        : parsePostData(request.requestBody);
      return response({});
    });

    await render(
      <template>
        <NewLotteryPage @model={{this.model}} />
        <DialogHolder />
      </template>
    );

    assert.dom(".lottery-title-field input").hasValue("Pinwriter P7");
    assert.dom(".d-editor-input").hasValue(SOURCE.raw);
    assert.dom(".relottery-notice a").hasAttribute("href", "/t/printers/7");
    assert.dom("input[name=packetMode]").exists({ count: 1 });
    assert.dom("input[name=packetMode][value=ein]").isChecked();

    await click(".new-lottery-page button[type=submit]");
    await click(".dialog-footer .btn-primary");

    assert.strictEqual(sent.source_packet_post_id, 42);
    assert.strictEqual(sent.packet_mode, "ein");
    assert.strictEqual(sent.raw, SOURCE.raw);
  });
});
