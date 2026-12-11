using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace PrintShop.Migrations
{
    /// <inheritdoc />
    public partial class AddMultipleItemSale : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.AddColumn<string>(
                name: "ReceiptId",
                table: "Sales",
                type: "TEXT",
                maxLength: 40,
                nullable: true);
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.DropColumn(
                name: "ReceiptId",
                table: "Sales");
        }
    }
}
