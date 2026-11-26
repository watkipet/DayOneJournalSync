<?xml version="1.0" encoding="UTF-8"?>
<xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
  <xsl:output method="xml" encoding="UTF-8"/>
  <xsl:template match="/dayOne">
    <records><xsl:apply-templates select="entry"/></records>
  </xsl:template>
  <xsl:template match="entry">
    <record platform="day-one">
      <xsl:copy-of select="@id | @date | @modified | title"/>
      <body><xsl:value-of select="text"/></body>
      <xsl:if test="starred"><bookmark><xsl:value-of select="starred"/></bookmark></xsl:if>
      <xsl:copy-of select="native"/>
    </record>
  </xsl:template>
</xsl:stylesheet>
